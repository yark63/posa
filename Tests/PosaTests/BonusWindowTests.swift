import AppKit
import Carbon.HIToolbox
import Foundation
import Testing
@testable import PosaCore

/// Windows, screens and shortcuts: the smaller defects of the second code review, fixed after 0.4.2.
@MainActor
@Suite("Bonus fixes, windows", .serialized)
struct BonusWindowTests {
    private let store = ShelfStore()
    private let coordinator: ShelfWindowCoordinator
    private let preferences: PreferencesStore

    init() {
        _ = NSApplication.shared
        preferences = PreferencesStore(defaults: makeTestDefaults())
        let actions = ShelfActionController(store: store, preferences: preferences)
        coordinator = ShelfWindowCoordinator(store: store, preferences: preferences, actions: actions)
        store.onChange = { [weak coordinator] in coordinator?.syncAllPanels() }
    }

    private func link(_ index: Int) -> ShelfItem { .fromWebURL(URL(string: "https://example.com/\(index)")!) }

    private func closeAll() { store.shelves.map(\.id).forEach(store.closeShelf) }

    /// The click that closes a menu from its own button must not open it again.
    @Test func aClickOnItsButtonIsLeftToTheButton() throws {
        let shelf = coordinator.openShelf(with: [link(1), link(2)], near: NSPoint(x: 400, y: 400), appearInstant: true, mayFocus: false)
        defer { closeAll() }
        let panel = try #require(coordinator.floatingPanel(for: shelf.id))
        panel.contentView?.layoutSubtreeIfNeeded()
        coordinator.togglePalette(for: shelf.id, items: shelf.items, anchorCardRect: panel.cardFrame)
        let palette = try #require(coordinator.activePalette), button = try #require(palette.openerRect)
        #expect(panel.cardFrame.contains(button))
        palette.clickedOutside(at: NSPoint(x: button.midX, y: button.midY))
        #expect(coordinator.activePalette === palette)
        coordinator.togglePalette(for: shelf.id, items: shelf.items, anchorCardRect: panel.cardFrame)
        #expect(coordinator.activePalette == nil)

        coordinator.togglePalette(for: shelf.id, items: shelf.items, anchorCardRect: panel.cardFrame)
        coordinator.activePalette?.clickedOutside(at: NSPoint(x: button.maxX + 200, y: button.midY))
        #expect(coordinator.activePalette == nil)
    }

    @Test func escapeCancelsEveryQuestion() {
        let alert = NSAlert()
        alert.addButton(withTitle: "Effacer").hasDestructiveAction = true
        alert.addCancelButton()
        #expect(alert.buttons.map(\.title) == ["Effacer", "Annuler"] && alert.buttons[1].keyEquivalent == "\u{1b}")
    }

    /// macOS asks every scroll view for its wide bar when a mouse is plugged in.
    @Test func theScrollBarNeverTakesWidthFromTheList() {
        let scroll = OverlayScrollView(frame: NSRect(x: 0, y: 0, width: 276, height: 300))
        scroll.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 276, height: 900))
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .legacy
        scroll.tile()
        #expect(scroll.contentSize.width == 276)
    }

    /// Photos and Mail write their file after the drop. AppKit only allows a real promise during a real drag,
    /// so this follows what the drop target keeps while it waits.
    @Test func aPromisedFileSurvivesTheClosingOfItsShelf() async throws {
        let shelf = coordinator.openShelf(with: [], near: NSPoint(x: 400, y: 400), appearInstant: true, mayFocus: false)
        defer { closeAll() }
        func card(in view: NSView?) -> FrostedSquareCardView? {
            (view as? FrostedSquareCardView) ?? view?.subviews.lazy.compactMap { card(in: $0) }.first
        }
        weak let panel = coordinator.floatingPanel(for: shelf.id)
        var deliver: (@MainActor ([ShelfItem]) -> Void)?
        try autoreleasepool { deliver = try #require(card(in: panel?.contentView)).delivery() }
        store.closeShelf(shelf.id)
        try await Task.sleep(for: .milliseconds(800)) // the closed window has left the screen
        #expect(store.shelves.isEmpty && panel != nil)
        deliver?([link(1)])
        #expect(store.shelves.count == 1 && store.shelves[0].id != shelf.id && store.shelves[0].items.count == 1)
        deliver = nil
        for _ in 0..<40 where panel != nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(panel == nil) // and nothing keeps it afterwards
    }

    @Test func aLateDropOnAClosedShelfOpensAnother() throws {
        let shelf = coordinator.openShelf(with: [link(1)], near: NSPoint(x: 400, y: 400), appearInstant: true, mayFocus: false)
        defer { closeAll() }
        let panel = try #require(coordinator.floatingPanel(for: shelf.id))
        panel.onDropItems?([link(2)])
        #expect(store.shelves.count == 1 && store.shelves[0].items.count == 2)
        store.closeShelf(shelf.id)
        panel.onDropItems?([link(3)])
        #expect(store.shelves.count == 1 && store.shelves[0].id != shelf.id && store.shelves[0].items.count == 1)
    }

    @Test func dockedTabsFindTheirEdgeAgain() throws {
        let screen = try #require(NSScreen.screens.first)
        defer { closeAll() }
        for index in 0..<2 {
            let shelf = coordinator.openShelf(with: [link(index)], near: NSPoint(x: screen.frame.midX, y: screen.frame.midY), appearInstant: true, mayFocus: false)
            store.setDockEdge(.right, for: shelf.id)
        }
        let tabs = Array(coordinator.edgePanels.values), before = Set(tabs.map(\.frame.origin.y))
        #expect(tabs.count == 2 && before.count == 2)
        tabs.forEach { $0.setFrameOrigin(NSPoint(x: 9_000, y: 9_000)) } // where an unplugged screen was
        coordinator.replaceEdgeTabs()
        #expect(tabs.allSatisfy { $0.frame.maxX == screen.frame.maxX && $0.displayID == screen.displayID })
        #expect(abs(tabs[0].frame.midY - tabs[1].frame.midY) >= Tokens.Layout.edgeTabHeight)
        #expect(zip(before.sorted(), tabs.map(\.frame.origin.y).sorted()).allSatisfy { abs($0 - $1) <= 1 })
    }

    @Test func aTabStaysInsideASmallerScreen() {
        let screen = NSRect(x: -1280, y: 100, width: 1280, height: 720), visible = NSRect(x: -1280, y: 140, width: 1280, height: 655)
        for midY in [-500, 400, 3_000] as [CGFloat] {
            let left = EdgeDockPanel.frame(edge: .left, screen: screen, visible: visible, midY: midY)
            let right = EdgeDockPanel.frame(edge: .right, screen: screen, visible: visible, midY: midY)
            #expect(left.minX == -1280 && right.maxX == 0)
            #expect(visible.contains(left) && visible.minY < right.minY && right.maxY < visible.maxY)
        }
    }

    @Test func aShortcutKeptByAnotherAppIsReported() {
        let combo = KeyCombo(keyCode: UInt32(kVK_F19), modifiers: UInt32(controlKey | optionKey | shiftKey))
        let free = KeyCombo(keyCode: UInt32(kVK_F18), modifiers: UInt32(controlKey | optionKey | shiftKey))
        var owner: EventHotKeyRef?
        let id = EventHotKeyID(signature: 0x54455354, id: 1)
        #expect(RegisterEventHotKey(combo.keyCode, combo.modifiers, id, GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &owner) == noErr)
        let manager = GlobalHotKeyManager()
        manager.register([.newFloatingShelf: combo, .focusShelf: free])
        #expect(manager.takenElsewhere == [.newFloatingShelf])
        if let owner { UnregisterEventHotKey(owner) }
        manager.register([.newFloatingShelf: combo, .focusShelf: free])
        #expect(manager.takenElsewhere.isEmpty)
        manager.unregisterAll()
    }

    @Test func watchedFoldersAreMatchedToTheirDisk() {
        let disk = URL(filePath: "/Volumes/Photos", directoryHint: .isDirectory)
        #expect(AppDelegate.isFolder(URL(filePath: "/Volumes/Photos/Import"), on: disk))
        #expect(AppDelegate.isFolder(URL(filePath: "/Volumes/Photos"), on: disk))
        #expect(!AppDelegate.isFolder(URL(filePath: "/Volumes/Photos 2/Import"), on: disk))
        #expect(!AppDelegate.isFolder(URL(filePath: "/Users/exemple/Downloads"), on: disk))
    }

    @Test func filesLeaveAsCopiesUnlessMovingWasChosen() {
        #expect(ShelfDragOut.operations(moving: false, in: .outsideApplication) == .copy)
        #expect(ShelfDragOut.operations(moving: true, in: .withinApplication) == .copy)
        #expect(ShelfDragOut.operations(moving: true, in: .outsideApplication).contains(.move))
    }
}
