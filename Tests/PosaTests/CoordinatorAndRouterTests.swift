import AppKit
import Foundation
import Testing
@testable import PosaCore

@MainActor
@Suite("ShelfWindowCoordinator & ExternalInputRouter")
struct CoordinatorAndRouterTests {

    @Test("ShelfWindowCoordinator applies explicit anchor per shelf and dismisses open palette when shelf closes")
    func explicitAnchorAndPaletteDismissOnShelfClose() {
        _ = NSApplication.shared
        let store = ShelfStore()
        let preferences = PreferencesStore(defaults: makeTestDefaults())
        let actions = ShelfActionController(store: store, preferences: preferences)
        let coordinator = ShelfWindowCoordinator(store: store, preferences: preferences, actions: actions)
        store.onChange = { coordinator.syncAllPanels() }

        let anchor = NSPoint(x: 420, y: 520)
        let item = ShelfItem(kind: .webURL(url: URL(string: "https://example.com")!, title: nil), displayName: "Exemple", byteSize: 0)
        let shelf = coordinator.openShelf(with: [item], near: anchor, appearInstant: true, mayFocus: false)

        let panel = coordinator.floatingPanel(for: shelf.id)
        #expect(panel != nil)
        if let panel {
            // Mouth of the pocket lands at the requested anchor
            #expect(abs(panel.cardFrame.midX - anchor.x) <= 2)
            #expect(abs(panel.cardFrame.maxY - Tokens.Layout.pocketMouth - anchor.y) <= 2)
            panel.alphaValue = 0
            coordinator.togglePalette(for: shelf.id, items: shelf.items, anchorCardRect: panel.cardFrame)
            #expect(coordinator.activePalette?.shelfID == shelf.id)
        }

        // Closing the shelf via store (like the global "Close all shelves" hotkey) must dismiss its palette too
        store.closeShelf(shelf.id)
        #expect(coordinator.activePalette == nil)
        #expect(coordinator.floatingPanel(for: shelf.id) == nil)
    }

    @Test("ExternalInputRouter enforces posa:// trust boundaries and clears the share pasteboard")
    func externalInputRouterTrustBoundaries() {
        let store = ShelfStore()
        let item = ShelfItem(kind: .webURL(url: URL(string: "https://example.com/1")!, title: nil), displayName: "Lien", byteSize: 0)
        let closed = store.createShelf(items: [item])
        store.closeShelf(closed.id)

        var commands: [AppDelegate.Command] = []
        var reopened: [UUID] = []
        var added: [[ShelfItem]] = []

        let router = ExternalInputRouter(
            store: store,
            preferredAnchor: { NSPoint(x: 300, y: 300) },
            onAddItems: { items, _ in added.append(items) },
            onPerform: { commands.append($0) },
            onReopenRecent: { reopened.append($0) }
        )

        let fakeShareBoard = NSPasteboard.Name("dev.yark63.posa.share.test.\(UUID().uuidString)")
        let board = NSPasteboard(name: fakeShareBoard)
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("https://example.com/shared", forType: .string)

        let unknownID = UUID()
        router.handleOpenURLs([
            URL(string: "posa://new")!,
            URL(string: "posa://clipboard")!,
            URL(string: "posa://reopen")!,
            URL(string: "posa://recent/\(unknownID.uuidString)")!,
            URL(string: "posa://recent/\(closed.id.uuidString)")!,
            URL(string: "posa://shared")!,
            URL(string: "posa://open?file=/etc/passwd")!
        ], sharePasteboardName: fakeShareBoard)

        #expect(commands == [.newShelf, .clipboard, .reopen])
        #expect(reopened == [closed.id])
        #expect(added.count == 1)
        #expect(added.first?.count == 1)
        // Share pasteboard must be emptied immediately after reading
        #expect(board.string(forType: .string) == nil)
    }
}
