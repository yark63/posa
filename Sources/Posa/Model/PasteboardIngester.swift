import AppKit
import Foundation
import UniformTypeIdentifiers

/// Converts `NSPasteboard` payloads (drag sessions or explicit Clipboard-to-Shelf) into reference-only `ShelfItem`s.
/// Never polls the clipboard; only invoked on explicit user drop or shortcut.
public enum PasteboardIngester {
    public static let supportedPasteboardTypes: [NSPasteboard.PasteboardType] = [
        .fileURL,
        .URL,
        .png,
        .tiff,
        .string
    ] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }

    /// Reads a drop. Photos, Mail and browsers often hand over a promise instead of a file: they write it into
    /// Posa's private folder first, so `completion` may come later (then `onWaiting` is called at once).
    /// Returns `false` when there is nothing to take.
    @MainActor
    public static func receive(
        from pasteboard: NSPasteboard,
        tempDirectory: URL = defaultTempDirectory(),
        onWaiting: () -> Void = {},
        completion: @escaping @MainActor ([ShelfItem]) -> Void
    ) -> Bool {
        let hasFiles = pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        let isOwnText = pasteboard.types?.contains(TextPromiseProvider.marker) == true
        let promises = hasFiles || isOwnText ? [] : (pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver] ?? [])
        guard !promises.isEmpty else {
            let items = extractItems(from: pasteboard, tempDirectory: tempDirectory)
            guard !items.isEmpty else { return false }
            completion(items)
            return true
        }
        let folder = tempDirectory.appendingPathComponent("Reçus/\(UUID().uuidString)", isDirectory: true)
        guard (try? FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )) != nil else { return false }

        // The web address still counts if the app never delivers its file
        let fallback = pasteboard.types?.contains(.URL) == true ? extractItems(from: pasteboard, tempDirectory: tempDirectory) : []
        let gathering = PromiseGathering(expected: promises.reduce(0) { $0 + max(1, $1.fileTypes.count) }) { urls in
            completion(urls.isEmpty ? fallback : urls.map { ShelfItem.fromFileURL($0, isManagedTemporary: true) })
        }
        onWaiting()
        for promise in promises {
            promise.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: promiseQueue) { @Sendable url, error in
                // Called on `promiseQueue`: without `@Sendable`, Swift takes this for main thread code
                let received = error == nil ? url : nil
                Task { @MainActor in gathering.add(received) }
            }
        }
        return true
    }

    /// What a drop target hands to `receive`. A promised file may arrive after its window has left the screen
    /// (shelf closed, screens changed): the window is kept until then, to pass the file on.
    @MainActor
    static func delivery(
        keeping window: NSWindow?, _ deliver: @escaping @MainActor ([ShelfItem]) -> Void
    ) -> @MainActor ([ShelfItem]) -> Void {
        { items in
            withExtendedLifetime(window) {
                if items.isEmpty { NSSound.beep() } else { deliver(items) }
            }
        }
    }

    private static let promiseQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        return queue
    }()

    /// Extracts shelf items from an `NSPasteboard` (either dragging pasteboard or `NSPasteboard.general`).
    public static func extractItems(
        from pasteboard: NSPasteboard,
        tempDirectory: URL = defaultTempDirectory()
    ) -> [ShelfItem] {
        // 1. File URLs take top priority (Finder, Desktop, apps dragging files)
        if let fileURLs = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !fileURLs.isEmpty {
            // A result dragged or pasted from one shelf to another is still a temporary file
            return fileURLs.map { ShelfItem.fromFileURL($0, isManagedTemporary: isInside(tempDirectory, $0)) }
        }

        // 2. Web URLs (Safari, Chrome, Helium, etc.)
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] {
            let webURLs = urls.filter(ShelfItem.isWebLink)
            if !webURLs.isEmpty {
                let title = pasteboard.string(forType: NSPasteboard.PasteboardType("public.url-name"))
                return webURLs.map { ShelfItem.fromWebURL($0, title: title) }
            }
        }

        // 3. Raw images (screenshots copied to clipboard, dragged web images without file URL)
        // Written once to managed temp PNGs so RAM stays ~0 MB and Quick Look / AirDrop work natively.
        var rawImages: [ShelfItem] = []
        for pbItem in pasteboard.pasteboardItems ?? [] {
            if let pngData = pbItem.data(forType: .png) {
                if let fileURL = writeTempData(pngData, extension: "png", prefix: "Capture", directory: tempDirectory) {
                    rawImages.append(ShelfItem.fromFileURL(fileURL, isManagedTemporary: true))
                }
            } else if let tiffData = pbItem.data(forType: .tiff),
                      let bitmap = NSBitmapImageRep(data: tiffData),
                      let pngData = bitmap.representation(using: .png, properties: [:]) {
                if let fileURL = writeTempData(pngData, extension: "png", prefix: "Image", directory: tempDirectory) {
                    rawImages.append(ShelfItem.fromFileURL(fileURL, isManagedTemporary: true))
                }
            }
        }
        if !rawImages.isEmpty { return rawImages }

        // 4. Plain text snippets (detecting bare http/https URLs cleanly)
        if let text = pasteboard.string(forType: .string) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return [] }

            if !trimmed.contains(where: \.isWhitespace),
               let url = URL(string: trimmed),
               ShelfItem.isWebLink(url),
               url.host != nil {
                return [ShelfItem.fromWebURL(url)]
            }

            let rich = UserDefaults.standard.bool(forKey: PreferencesStore.plainTextKey) ? nil : pasteboard.data(forType: .rtf)
            let tempURL = writeTempData(
                rich ?? Data(text.utf8),
                extension: rich == nil ? "txt" : "rtf",
                prefix: "Note",
                directory: tempDirectory
            )
            return [ShelfItem.fromText(text, tempFileURL: tempURL)]
        }

        return []
    }

    public static func defaultTempDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Posa", isDirectory: true)
    }

    static func isInside(_ folder: URL, _ url: URL) -> Bool {
        func path(_ url: URL) -> String {
            let path = url.standardizedFileURL.path
            // The same temporary folder is written both ways by macOS
            return path.hasPrefix("/private/") ? String(path.dropFirst("/private".count)) : path
        }
        return path(url).hasPrefix(path(folder) + "/")
    }

    /// Keeps received data as a temporary file, in a folder of its own so its name stays clean.
    static func storeTemporary(_ data: Data, named name: String, in directory: URL = defaultTempDirectory()) -> ShelfItem? {
        let folder = directory.appendingPathComponent("Reçus/\(UUID().uuidString)", isDirectory: true)
        let safeName = (name as NSString).lastPathComponent.replacingOccurrences(of: ":", with: "-")
        let url = folder.appendingPathComponent(["", ".", "..", "/"].contains(safeName) ? "Fichier" : safeName)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try data.write(to: url, options: .atomic)
            return .fromFileURL(url, isManagedTemporary: true)
        } catch {
            return nil
        }
    }

    private static func writeTempData(
        _ data: Data,
        extension ext: String,
        prefix: String,
        directory: URL
    ) -> URL? {
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let stamp = shortTimestamp()
            let unique = String(UUID().uuidString.prefix(4)).lowercased()
            let fileURL = directory.appendingPathComponent("\(prefix)-\(stamp)-\(unique).\(ext)")
            try data.write(to: fileURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            return fileURL
        } catch {
            return nil
        }
    }

    private static func shortTimestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HHmmss"
        return formatter.string(from: Date())
    }
}

/// Waits for every promised file, and gives up on the missing ones when nothing has arrived for a while.
@MainActor
final class PromiseGathering {
    private var remaining: Int
    private var urls: [URL] = []
    private var finish: (([URL]) -> Void)?
    private var timeout: Task<Void, Never>?
    private let patience: Duration

    init(expected: Int, patience: Duration = .seconds(90), finish: @escaping ([URL]) -> Void) {
        remaining = expected
        self.patience = patience
        self.finish = finish
        restartTimeout()
    }

    func add(_ url: URL?) {
        guard finish != nil else { return }
        if let url { urls.append(url) }
        remaining -= 1
        if remaining <= 0 { complete() } else { restartTimeout() }
    }

    private func restartTimeout() {
        timeout?.cancel()
        timeout = Task { [patience] in
            try? await Task.sleep(for: patience)
            if !Task.isCancelled { self.complete() }
        }
    }

    private func complete() {
        timeout?.cancel()
        let done = finish
        finish = nil
        done?(urls)
    }
}
