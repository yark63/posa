import Foundation

/// Copies, moves, renames and zips files. Never overwrites an existing file.
enum FilePlacement {
    static func exists(_ url: URL) -> Bool {
        // Also true for a broken symbolic link, which `fileExists` would miss
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    /// "photo.jpg", then "photo 2.jpg", "photo 3.jpg"...
    static func freeURL(in folder: URL, stem: String, ext: String) -> URL {
        var number = 1
        while true {
            let name = (number == 1 ? stem : "\(stem) \(number)") + (ext.isEmpty ? "" : ".\(ext)")
            let candidate = folder.appendingPathComponent(name)
            if !exists(candidate) { return candidate }
            number += 1
        }
    }

    static func freeURL(in folder: URL, for source: URL) -> URL {
        isPlainDirectory(source)
            ? freeURL(in: folder, stem: source.lastPathComponent, ext: "")
            : freeURL(in: folder, stem: source.stem, ext: source.pathExtension)
    }

    static func isPlainDirectory(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return values?.isDirectory == true && values?.isPackage != true
    }

    /// Copies or moves each file into `folder`; one failure never stops the others.
    static func place(_ sources: [URL], into folder: URL, moving: Bool) -> ActionOutcome {
        var outcome = ActionOutcome()
        let folder = folder.standardizedFileURL
        for source in sources {
            do {
                guard exists(source) else { throw ActionError.unreadable(source.lastPathComponent) }
                let path = source.resolvingSymlinksInPath().path
                let targetFolder = folder.resolvingSymlinksInPath().path
                if targetFolder == path || targetFolder.hasPrefix(path + "/") {
                    throw ActionError.insideItself(source.lastPathComponent)
                }
                if moving, source.deletingLastPathComponent().resolvingSymlinksInPath().path == targetFolder {
                    continue // already there
                }
                let target = freeURL(in: folder, for: source)
                if moving {
                    try FileManager.default.moveItem(at: source, to: target)
                    outcome.relocated[source] = target
                } else {
                    try FileManager.default.copyItem(at: source, to: target)
                    outcome.copiedCount += 1
                }
            } catch {
                outcome.failures.append(error.localizedDescription)
            }
        }
        return outcome
    }

    static func zip(_ sources: [URL], in folder: URL) throws -> URL {
        guard !sources.isEmpty else { throw ActionError.nothingToDo }
        for source in sources where !exists(source) { throw ActionError.unreadable(source.lastPathComponent) }

        let name = sources.count == 1 ? (isPlainDirectory(sources[0]) ? sources[0].lastPathComponent : sources[0].stem) : "Archive"
        let target = freeURL(in: folder, stem: name, ext: "zip")

        // The files are gathered first (instant clones on the same disk), so names can never clash in the ZIP
        let staging = folder.appendingPathComponent(".zip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        for source in sources {
            try FileManager.default.copyItem(at: source, to: freeURL(in: staging, for: source))
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--sequesterRsrc", staging.path, target.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0, exists(target) else {
            try? FileManager.default.removeItem(at: target)
            throw ActionError.zipFailed
        }
        return target
    }
}

/// Renames several files at once. Extensions are kept.
public enum BatchRename: Equatable, Sendable {
    case replace(find: String, with: String)
    case number(base: String, start: Int)
    case affix(prefix: String, suffix: String)

    public func newNames(for urls: [URL]) -> [String] {
        let digits = String(urls.count + max(0, startNumber) - 1).count
        return urls.enumerated().map { index, url in
            let isFolder = FilePlacement.isPlainDirectory(url)
            let stem = isFolder ? url.lastPathComponent : url.stem
            let ext = isFolder || url.pathExtension.isEmpty ? "" : ".\(url.pathExtension)"
            switch self {
            case .replace(let find, let with):
                return (find.isEmpty ? stem : stem.replacingOccurrences(of: find, with: with)) + ext
            case .number(let base, let start):
                let number = String(start + index)
                let padded = String(repeating: "0", count: max(0, digits - number.count)) + number
                return (base.isEmpty ? padded : "\(base) \(padded)") + ext
            case .affix(let prefix, let suffix):
                return prefix + stem + suffix + ext
            }
        }
    }

    private var startNumber: Int {
        if case .number(_, let start) = self { return start }
        return 0
    }

    /// Checks everything first, then renames all files or none.
    public func apply(to urls: [URL]) throws -> [URL: URL] {
        let names = newNames(for: urls)
        var targets: [(from: URL, to: URL)] = []
        var claimed = Set<String>()
        let sources = Set(urls.map { $0.standardizedFileURL.path.lowercased() })

        for (url, name) in zip(urls, names) {
            guard FilePlacement.exists(url) else { throw ActionError.unreadable(url.lastPathComponent) }
            let stem = (name as NSString).deletingPathExtension
            guard !stem.trimmingCharacters(in: .whitespaces).isEmpty, !name.hasPrefix("."),
                  !name.contains("/"), !name.contains(":"), !name.contains("\0"), name.utf8.count <= 255 else {
                throw ActionError.invalidName(name)
            }
            let target = url.deletingLastPathComponent().appendingPathComponent(name).standardizedFileURL
            let key = target.path.lowercased()
            guard claimed.insert(key).inserted, sources.contains(key) || !FilePlacement.exists(target) else {
                throw ActionError.nameTaken(name)
            }
            if target.lastPathComponent != url.lastPathComponent { targets.append((url, target)) }
        }

        // A file whose new name is free is renamed directly. Only names that wait for each other ("1 -> 2, 2 -> 1") go
        // through a temporary one, visible so that nothing is lost if the Mac stops there. Any failure puts everything back.
        func key(_ url: URL) -> String { url.standardizedFileURL.path.lowercased() }
        var waiting = targets.map { (from: $0.from, to: $0.to, target: key($0.to)) }
        var occupied = Set(targets.map { key($0.from) })
        var done: [(from: URL, to: URL)] = []
        do {
            while !waiting.isEmpty {
                var blocked: [(from: URL, to: URL, target: String)] = []
                for next in waiting {
                    guard !occupied.contains(next.target) else {
                        blocked.append(next)
                        continue
                    }
                    try FileManager.default.moveItem(at: next.from, to: next.to)
                    done.append((next.from, next.to))
                    occupied.remove(key(next.from))
                }
                if blocked.count == waiting.count {
                    let from = blocked[0].from
                    let parking = FilePlacement.freeURL(
                        in: from.deletingLastPathComponent(), stem: "Renommage en cours", ext: from.pathExtension
                    )
                    try FileManager.default.moveItem(at: from, to: parking)
                    done.append((from, parking))
                    occupied.remove(key(from))
                    blocked[0].from = parking
                }
                waiting = blocked
            }
        } catch {
            for (from, to) in done.reversed() { try? FileManager.default.moveItem(at: to, to: from) }
            throw error
        }
        return Dictionary(uniqueKeysWithValues: targets.map { ($0.from, $0.to) })
    }
}
