import AppKit
import Foundation
import UniformTypeIdentifiers

/// Reference-only representation of an item resting on a Posa shelf.
/// Original user files are never copied into RAM, modified, moved, or deleted.
public struct ShelfItem: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Reference to a file or folder on disk.
        /// `isManagedTemporary` is true ONLY for files Posa itself created in `NSTemporaryDirectory()/Posa/`
        /// (for example, a clipboard screenshot). Original user files always have `isManagedTemporary == false`.
        case file(url: URL, isDirectory: Bool, isManagedTemporary: Bool)
        /// Reference to a web URL dropped from a browser or clipboard.
        case webURL(url: URL, title: String?)
        /// Lightweight text snippet. `tempFileURL` is an optional managed `.txt` file for Quick Look / AirDrop.
        case text(content: String, tempFileURL: URL?)
    }

    public let id: UUID
    public let kind: Kind
    public let displayName: String
    public let byteSize: Int64
    /// A huge folder is not counted to the end: its real size is larger than `byteSize`.
    public let sizeIsPartial: Bool
    public let addedAt: Date

    public init(
        id: UUID = UUID(),
        kind: Kind,
        displayName: String,
        byteSize: Int64,
        sizeIsPartial: Bool = false,
        addedAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.displayName = displayName
        self.byteSize = max(0, byteSize)
        self.sizeIsPartial = sizeIsPartial
        self.addedAt = addedAt
    }

    /// Stable key used to prevent duplicates within the same shelf.
    public var dedupKey: String {
        switch kind {
        case .file(let url, _, _):
            return "file://\(url.standardizedFileURL.path)"
        case .webURL(let url, _):
            return "url://\(url.absoluteString)"
        case .text(let content, _):
            return "text://\(content)"
        }
    }

    /// File URL if this item is backed by a file on disk (either user original or managed temp).
    public var fileURL: URL? {
        switch kind {
        case .file(let url, _, _):
            return url
        case .text(_, let tempFileURL):
            return tempFileURL
        case .webURL:
            return nil
        }
    }

    /// Managed temporary URL owned exclusively by Posa, safe to delete once purged from all shelves and undo stack.
    public var managedTemporaryURL: URL? {
        switch kind {
        case .file(let url, _, let isManagedTemporary):
            return isManagedTemporary ? url : nil
        case .text(_, let tempFileURL):
            return tempFileURL
        case .webURL:
            return nil
        }
    }

    /// URL suitable for Quick Look preview or macOS Share Sheet.
    public var shareableObject: Any {
        switch kind {
        case .file(let url, _, _):
            return url
        case .webURL(let url, _):
            return url
        case .text(let content, let tempFileURL):
            return tempFileURL ?? content
        }
    }

    public var isDirectory: Bool {
        if case .file(_, let isDirectory, _) = kind {
            return isDirectory
        }
        return false
    }

    /// True when the item is a visual image/photo that should render full-bleed inside preview cards
    /// without a redundant extension badge covering the artwork.
    public var isImageFile: Bool {
        guard case .file(let url, let isDirectory, _) = kind, !isDirectory else {
            return false
        }
        if let type = UTType(filenameExtension: url.pathExtension) {
            return type.conforms(to: .image)
        }
        return false
    }

    public var fileExtensionLabel: String {
        switch kind {
        case .file(let url, let isDirectory, _):
            if isDirectory { return "Dossier" }
            let ext = url.pathExtension.uppercased()
            return ext.isEmpty ? "Fichier" : ext
        case .webURL(let url, _):
            return url.host ?? "Lien"
        case .text:
            return "Texte"
        }
    }

    /// Builds an `NSPasteboardWriting` object for native AppKit drag-out.
    @MainActor
    public func makePasteboardWriter(inBatch: Bool = false) -> NSPasteboardWriting {
        switch kind {
        case .file(let url, _, _):
            return url as NSURL
        case .webURL(let url, _):
            return url as NSURL
        case .text(let content, let file):
            // Dragged with other items, a snippet is a file like them: receivers rarely accept a mix
            if inBatch, let file { return file as NSURL }
            return TextPromiseProvider(text: content, rtf: richText, name: displayName)
        }
    }

    /// Same content for a copy: a snippet is pasted as text, never as a file.
    @MainActor
    public func makeClipboardWriter() -> NSPasteboardWriting {
        guard case .text(let content, _) = kind else { return makePasteboardWriter() }
        let item = NSPasteboardItem()
        if let richText { item.setData(richText, forType: .rtf) }
        item.setString(content, forType: .string)
        return item
    }

    /// The formatted version of a snippet, when it has one.
    private var richText: Data? {
        guard case .text(_, let file?) = kind, file.pathExtension == "rtf" else { return nil }
        return try? Data(contentsOf: file)
    }

    // MARK: - Factory helpers

    /// Creates a reference-only `ShelfItem` from an existing file or folder URL.
    public static func fromFileURL(
        _ url: URL,
        isManagedTemporary: Bool = false,
        fileManager: FileManager = .default
    ) -> ShelfItem {
        let standardized = url.standardizedFileURL
        let resourceValues = try? standardized.resourceValues(
            forKeys: [.isDirectoryKey, .isPackageKey, .fileSizeKey, .totalFileSizeKey, .localizedNameKey]
        )
        let isDirectory = (resourceValues?.isDirectory ?? false) && !(resourceValues?.isPackage ?? false)
        let name = resourceValues?.localizedName ?? standardized.lastPathComponent
        let size: Int64
        var isPartial = false
        if isDirectory {
            (size, isPartial) = boundedDirectorySize(at: standardized, fileManager: fileManager, maxEntries: 1500)
        } else {
            size = Int64(resourceValues?.fileSize ?? resourceValues?.totalFileSize ?? 0)
        }

        return ShelfItem(
            kind: .file(url: standardized, isDirectory: isDirectory, isManagedTemporary: isManagedTemporary),
            displayName: name,
            byteSize: size,
            sizeIsPartial: isPartial
        )
    }

    /// The only addresses kept on a shelf: anything else could launch another app when opened.
    static func isWebLink(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased())
    }

    public static func fromWebURL(_ url: URL, title: String? = nil) -> ShelfItem {
        let cleanTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name: String
        if let cleanTitle, !cleanTitle.isEmpty {
            name = cleanTitle
        } else if let host = url.host, !host.isEmpty {
            name = host
        } else {
            name = url.absoluteString
        }
        return ShelfItem(
            kind: .webURL(url: url, title: cleanTitle),
            displayName: name,
            byteSize: 0
        )
    }

    public static func fromText(_ text: String, tempFileURL: URL? = nil) -> ShelfItem {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let firstLine = trimmed.split(whereSeparator: \.isNewline).first.map(String.init) ?? "Texte"
        let display = firstLine.count > 36 ? String(firstLine.prefix(36)) + "…" : firstLine
        let byteCount = Int64(text.utf8.count)
        return ShelfItem(
            kind: .text(content: text, tempFileURL: tempFileURL),
            displayName: display,
            byteSize: byteCount
        )
    }

    /// Computes directory size with a strict entry cap so dropping huge folders never stalls UI or burns CPU.
    private static func boundedDirectorySize(
        at url: URL,
        fileManager: FileManager,
        maxEntries: Int
    ) -> (bytes: Int64, isPartial: Bool) {
        guard let enumerator = fileManager.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return (0, false)
        }

        var total: Int64 = 0
        var count = 0
        for case let fileURL as URL in enumerator {
            count += 1
            if count > maxEntries {
                return (total, true)
            }
            if let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               values.isRegularFile == true,
               let fileSize = values.fileSize {
                total += Int64(fileSize)
            }
        }
        return (total, false)
    }
}
