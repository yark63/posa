import AppKit
import Foundation

/// Routes external entry points (`posa://` URLs, Share extension pasteboard, Finder Services, Shortcuts)
/// while enforcing trust boundaries: untrusted `posa://` links can never pick arbitrary file paths.
@MainActor
final class ExternalInputRouter {
    /// Filled by the share extension, emptied as soon as it is read.
    static let sharePasteboard = NSPasteboard.Name("dev.yark63.posa.share")

    private let store: ShelfStore
    private let onAddItems: ([ShelfItem], NSPoint) -> Void
    private let onPerform: (AppDelegate.Command) -> Void
    private let onReopenRecent: (UUID) -> Void
    private let preferredAnchor: () -> NSPoint

    init(
        store: ShelfStore,
        preferredAnchor: @escaping () -> NSPoint,
        onAddItems: @escaping ([ShelfItem], NSPoint) -> Void,
        onPerform: @escaping (AppDelegate.Command) -> Void,
        onReopenRecent: @escaping (UUID) -> Void
    ) {
        self.store = store
        self.preferredAnchor = preferredAnchor
        self.onAddItems = onAddItems
        self.onPerform = onPerform
        self.onReopenRecent = onReopenRecent
    }

    /// Files opened with Posa from Shortcuts, Raycast, Alfred or `open -a Posa`, and `posa://` commands.
    /// Any web page can call a `posa://` link: these commands never let the link choose a file.
    func handleOpenURLs(_ urls: [URL], sharePasteboardName: NSPasteboard.Name = ExternalInputRouter.sharePasteboard) {
        let files = urls.filter(\.isFileURL)
        if !files.isEmpty {
            onAddItems(files.map { ShelfItem.fromFileURL($0) }, preferredAnchor())
        }
        for url in urls where url.scheme == "posa" {
            switch url.host() {
            case "new":
                onPerform(.newShelf)
            case "clipboard":
                onPerform(.clipboard)
            case "reopen":
                onPerform(.reopen)
            case "recent":
                // From the widget. An unknown identifier is ignored in silence.
                if let id = UUID(uuidString: url.lastPathComponent),
                   store.recentShelves.contains(where: { $0.id == id }) {
                    onReopenRecent(id)
                }
            case "shared":
                let board = NSPasteboard(name: sharePasteboardName)
                let items = PasteboardIngester.extractItems(from: board)
                board.clearContents()
                if !items.isEmpty {
                    onAddItems(items, preferredAnchor())
                }
            default:
                break
            }
        }
    }

    func receive(_ files: [AppDelegate.IncomingFile]) {
        let items = files.compactMap { file -> ShelfItem? in
            switch file {
            case .reference(let url): return .fromFileURL(url)
            case .data(let data, let name): return PasteboardIngester.storeTemporary(data, named: name)
            }
        }
        if !items.isEmpty {
            onAddItems(items, preferredAnchor())
        }
    }

    /// Finder service "Ajouter à Posa" (right-click > Services). Returns an error message if empty.
    func handleFinderService(_ pasteboard: NSPasteboard, anchor: NSPoint = NSEvent.mouseLocation) -> String? {
        let items = PasteboardIngester.extractItems(from: pasteboard)
        guard !items.isEmpty else { return "Posa n'a trouvé aucun fichier." }
        onAddItems(items, anchor)
        return nil
    }

    var currentShelfFiles: [URL] {
        store.shelves.last { !$0.isEmpty }?.items.compactMap(\.fileURL) ?? []
    }
}
