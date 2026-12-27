import CoreServices
import Foundation

/// Watches one folder with kernel events (no polling at rest) and reports files once fully written.
/// Directory enumeration runs off the main thread so large trees never stall the UI.
@MainActor
public final class FolderWatcher {
    public let folder: URL
    private let onNewFiles: ([URL]) -> Void
    private let settleDelay: Duration
    private let includesSubfolders: Bool
    private let maxEntries: Int
    private let startedAt: Date
    nonisolated(unsafe) private var source: DispatchSourceFileSystemObject?
    nonisolated(unsafe) private var stream: FSEventStreamRef?
    private var knownPaths = Set<String>()
    private var knownInodes = Set<UInt64>()
    private var wasTruncated = false
    nonisolated(unsafe) private var initialScan: Task<Void, Never>?
    nonisolated(unsafe) private var settling: Task<Void, Never>?

    private final class WeakBox: @unchecked Sendable {
        weak var watcher: FolderWatcher?
        init(_ watcher: FolderWatcher) { self.watcher = watcher }
    }

    private nonisolated static let partialExtensions: Set<String> = ["crdownload", "download", "part", "partial", "opdownload", "tmp"]
    private static let maxChecks = 1800
    /// Beyond this, the deepest files of a huge tree are ignored rather than slowing the Mac down.
    public static let defaultMaxEntries = 5000

    private struct Entry: Equatable, Sendable {
        let url: URL
        let inode: UInt64
        let size: UInt64
        let modified: Date?
        let addedAt: Date?

        /// Newest timestamp indicating when this file entered or was written in the folder.
        var latestDate: Date? {
            switch (addedAt, modified) {
            case let (a?, b?): return max(a, b)
            case let (a?, nil): return a
            case let (nil, b?): return b
            case (nil, nil): return nil
            }
        }
    }

    private struct ScanResult: Sendable {
        let entries: [Entry]
        let truncated: Bool
    }

    /// Returns `nil` when the folder cannot be opened (deleted, unplugged or refused by macOS).
    public init?(
        folder: URL,
        includesSubfolders: Bool = false,
        settleDelay: Duration = .milliseconds(800),
        maxEntries: Int = FolderWatcher.defaultMaxEntries,
        onNewFiles: @escaping ([URL]) -> Void
    ) {
        let descriptor = open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        self.folder = folder
        self.includesSubfolders = includesSubfolders
        self.settleDelay = settleDelay
        self.maxEntries = max(1, maxEntries)
        self.startedAt = Date()
        self.onNewFiles = onNewFiles

        if includesSubfolders {
            close(descriptor)
            let targetFolder = folder
            let limit = self.maxEntries
            initialScan = Task { [weak self] in
                let result = await Task.detached(priority: .utility) {
                    Self.scanEntries(in: targetFolder, includesSubfolders: true, maxEntries: limit)
                }.value
                guard let self, !Task.isCancelled else { return }
                // A file that arrived while this scan was running is new, not already known
                let start = self.startedAt
                self.remember(ScanResult(
                    entries: result.entries.filter { ($0.addedAt ?? .distantPast) < start }, truncated: result.truncated
                ))
            }
            startStream()
            return
        }

        remember(Self.scanEntries(in: folder, includesSubfolders: false, maxEntries: self.maxEntries))

        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.folderChanged() }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
    }

    deinit {
        initialScan?.cancel()
        settling?.cancel()
        source?.cancel()
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }

    public func stop() {
        initialScan?.cancel()
        initialScan = nil
        settling?.cancel()
        settling = nil
        source?.cancel()
        source = nil
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        stream = nil
    }

    /// The system reports changes anywhere under the folder. Uses a weak box so a callback can never touch a released watcher.
    private func startStream() {
        let box = WeakBox(self)
        var context = FSEventStreamContext()
        context.info = Unmanaged.passUnretained(box).toOpaque()
        context.retain = { info in
            guard let info else { return nil }
            _ = Unmanaged<WeakBox>.fromOpaque(info).retain()
            return info
        }
        context.release = { info in
            guard let info else { return }
            Unmanaged<WeakBox>.fromOpaque(info).release()
        }
        let created = withExtendedLifetime(box) {
            FSEventStreamCreate(
                nil,
                { _, info, _, _, _, _ in
                    guard let info else { return }
                    let box = Unmanaged<WeakBox>.fromOpaque(info).takeUnretainedValue()
                    MainActor.assumeIsolated { box.watcher?.folderChanged() }
                },
                &context, [folder.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3,
                FSEventStreamCreateFlags(kFSEventStreamCreateFlagNoDefer)
            )
        }
        guard let stream = created else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    private func folderChanged() {
        guard settling == nil else { return } // the running check already sees every new file
        let targetFolder = folder
        let recursive = includesSubfolders
        let limit = maxEntries
        settling = Task { [weak self] in
            if let initial = self?.initialScan {
                await initial.value
            }
            var previous: [Entry] = []
            for _ in 0..<Self.maxChecks {
                guard let self, !Task.isCancelled else { return }
                let scan = await Task.detached(priority: .utility) {
                    Self.scanEntries(in: targetFolder, includesSubfolders: recursive, maxEntries: limit)
                }.value
                guard !Task.isCancelled else { return }
                if scan.truncated { self.wasTruncated = true }

                let fresh = self.filterNewEntries(from: scan)
                let ready = fresh.filter(previous.contains)
                if !ready.isEmpty {
                    ready.forEach { self.knownPaths.insert($0.url.path); self.knownInodes.insert($0.inode) }
                    self.onNewFiles(ready.map(\.url))
                }
                previous = fresh.filter { !ready.contains($0) }
                if previous.isEmpty { break }
                try? await Task.sleep(for: self.settleDelay)
                if Task.isCancelled { return }
            }
            guard let self, !Task.isCancelled else { return }
            let finalScan = await Task.detached(priority: .utility) {
                Self.scanEntries(in: targetFolder, includesSubfolders: recursive, maxEntries: limit)
            }.value
            guard !Task.isCancelled else { return }
            self.remember(finalScan)
            self.settling = nil
        }
    }

    /// New means a new file under a new name: renaming or saving over an existing file does not count.
    /// When the tree was truncated at `maxEntries`, older files that slide into the window after a deletion are ignored.
    private func filterNewEntries(from scan: ScanResult) -> [Entry] {
        scan.entries.filter { entry in
            guard !knownInodes.contains(entry.inode), !knownPaths.contains(entry.url.path) else { return false }
            if wasTruncated || scan.truncated {
                guard let date = entry.latestDate, date >= startedAt else { return false }
            }
            return true
        }
    }

    private func remember(_ scan: ScanResult) {
        if scan.truncated { wasTruncated = true }
        knownPaths = Set(scan.entries.map(\.url.path))
        knownInodes = Set(scan.entries.map(\.inode))
    }

    private nonisolated static func scanEntries(
        in folder: URL,
        includesSubfolders: Bool,
        maxEntries: Int
    ) -> ScanResult {
        var urls: [URL] = []
        var truncated = false

        if includesSubfolders {
            if let enumerator = FileManager.default.enumerator(
                at: folder,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) {
                var visited = 0
                for case let url as URL in enumerator {
                    visited += 1
                    if visited > maxEntries {
                        truncated = true
                        break
                    }
                    if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == false {
                        urls.append(url)
                    }
                }
            }
        } else {
            let contents = (try? FileManager.default.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )) ?? []
            if contents.count > maxEntries {
                truncated = true
                urls = Array(contents.prefix(maxEntries))
            } else {
                urls = contents
            }
        }

        let entries: [Entry] = urls.compactMap { url in
            guard !partialExtensions.contains(url.pathExtension.lowercased()),
                  let values = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let inode = (values[.systemFileNumber] as? NSNumber)?.uint64Value else { return nil }
            let addedAt = (try? url.resourceValues(forKeys: [.addedToDirectoryDateKey]))?.addedToDirectoryDate
            return Entry(
                url: url,
                inode: inode,
                size: (values[.size] as? NSNumber)?.uint64Value ?? 0,
                modified: values[.modificationDate] as? Date,
                addedAt: addedAt
            )
        }
        return ScanResult(entries: entries, truncated: truncated)
    }
}
