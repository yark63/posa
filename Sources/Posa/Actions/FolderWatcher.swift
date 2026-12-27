import CoreServices
import Foundation

/// Watches one folder with kernel events (no polling at rest) and reports files once fully written.
@MainActor
public final class FolderWatcher {
    public let folder: URL
    private let onNewFiles: ([URL]) -> Void
    private let settleDelay: Duration
    private let includesSubfolders: Bool
    private var source: DispatchSourceFileSystemObject?
    private var stream: FSEventStreamRef?
    private var knownPaths = Set<String>()
    private var knownInodes = Set<UInt64>()
    private var settling: Task<Void, Never>?

    private static let partialExtensions: Set<String> = ["crdownload", "download", "part", "partial", "opdownload", "tmp"]
    private static let maxChecks = 1800
    /// Beyond this, the deepest files of a huge tree are ignored rather than slowing the Mac down.
    private static let maxEntries = 5000

    private struct Entry: Equatable {
        let url: URL
        let inode: UInt64
        let size: UInt64
        let modified: Date?
    }

    /// Returns `nil` when the folder cannot be opened (deleted, unplugged or refused by macOS).
    public init?(
        folder: URL, includesSubfolders: Bool = false, settleDelay: Duration = .milliseconds(800),
        onNewFiles: @escaping ([URL]) -> Void
    ) {
        let descriptor = open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        self.folder = folder
        self.includesSubfolders = includesSubfolders
        self.settleDelay = settleDelay
        self.onNewFiles = onNewFiles
        remember(list())
        if includesSubfolders {
            close(descriptor)
            startStream()
            return
        }

        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.folderChanged() }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
    }

    public func stop() {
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

    /// The system reports changes anywhere under the folder; `stop()` must be called before releasing the watcher.
    private func startStream() {
        var context = FSEventStreamContext()
        context.info = Unmanaged.passUnretained(self).toOpaque()
        guard let stream = FSEventStreamCreate(
            nil,
            { _, info, _, _, _, _ in
                guard let info else { return }
                let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
                MainActor.assumeIsolated { watcher.folderChanged() }
            },
            &context, [folder.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagNoDefer)
        ) else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    private func folderChanged() {
        guard settling == nil else { return } // the running check already sees every new file
        settling = Task { [weak self] in
            var previous: [Entry] = []
            for _ in 0..<Self.maxChecks {
                guard let self else { return }
                let fresh = self.newEntries()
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
            guard let self else { return }
            self.remember(self.list())
            self.settling = nil
        }
    }

    /// New means a new file under a new name: renaming or saving over an existing file does not count.
    private func newEntries() -> [Entry] {
        list().filter { !knownInodes.contains($0.inode) && !knownPaths.contains($0.url.path) }
    }

    private func remember(_ entries: [Entry]) {
        knownPaths = Set(entries.map(\.url.path))
        knownInodes = Set(entries.map(\.inode))
    }

    private func list() -> [Entry] {
        let urls: [URL]
        if includesSubfolders {
            urls = FileManager.default.enumerator(
                at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]
            )?.lazy.compactMap { $0 as? URL }.prefix(Self.maxEntries).filter {
                (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == false
            } ?? []
        } else {
            urls = (try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
            )) ?? []
        }
        return urls.compactMap { url in
            guard !Self.partialExtensions.contains(url.pathExtension.lowercased()),
                  let values = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let inode = (values[.systemFileNumber] as? NSNumber)?.uint64Value else { return nil }
            return Entry(
                url: url, inode: inode,
                size: (values[.size] as? NSNumber)?.uint64Value ?? 0,
                modified: values[.modificationDate] as? Date
            )
        }
    }
}
