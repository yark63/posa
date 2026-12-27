import AppKit
import Testing
@testable import PosaCore

@MainActor
struct ShelfCloseButtonTests {
    private func link(_ index: Int) -> ShelfItem {
        ShelfItem(kind: .webURL(url: URL(string: "https://example.com/\(index)")!, title: nil), displayName: "Lien \(index)", byteSize: 0)
    }

    /// What a click hits at a distance from the top right corner of the card.
    private func hit(_ panel: FloatingShelfPanel, fromRight x: CGFloat, fromTop y: CGFloat) -> NSView? {
        let card = panel.cardFrame
        return panel.contentView?.hitTest(NSPoint(x: card.maxX - x - panel.frame.minX, y: card.maxY - y - panel.frame.minY))
    }

    private func isClose(_ view: NSView?) -> Bool { view?.toolTip?.hasPrefix("Fermer") == true && view?.isHiddenOrHasHiddenAncestor == false }

    private func click(_ view: NSView) throws {
        let at = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        view.mouseDown(with: try event(.leftMouseDown))
        view.mouseUp(with: try event(.leftMouseUp))
    }

    /// Until an animation is over: its length depends on what the other tests do meanwhile.
    private func wait(until done: () -> Bool) async throws {
        for _ in 0..<100 where !done() { try await Task.sleep(for: .milliseconds(50)) }
    }

    private func isPile(_ view: NSView?) -> Bool { view is PocketPileView }

    @Test func closeStaysReachableInEveryState() async throws {
        _ = NSApplication.shared
        var closed = 0
        let shelf = Shelf(items: (0..<3).map(link))
        let panel = FloatingShelfPanel(shelf: shelf, anchorPoint: NSPoint(x: 500, y: 500))
        panel.onCloseRequested = { closed += 1 }
        panel.alphaValue = 0
        panel.presentImmediatelyForDrop()
        defer { panel.orderOut(nil) }
        panel.contentView?.layoutSubtreeIfNeeded()

        // On the pocket, at the end of the line
        #expect(isClose(hit(panel, fromRight: 26, fromTop: 165)))
        #expect(isClose(hit(panel, fromRight: 13, fromTop: 152)))
        #expect(!isClose(hit(panel, fromRight: 58, fromTop: 165)))

        // Open view: it used to have no close button at all
        let files = try #require(hit(panel, fromRight: 98, fromTop: 60))
        #expect(isPile(files))
        try click(files)
        try await wait { isClose(hit(panel, fromRight: 24, fromTop: 24)) && !isPile(hit(panel, fromRight: 98, fromTop: 60)) }
        #expect(!isPile(hit(panel, fromRight: 98, fromTop: 60)))
        let opened = hit(panel, fromRight: 24, fromTop: 24)
        #expect(isClose(opened))
        try click(try #require(opened))
        #expect(closed == 1)

        // Emptied from the open view: it used to be gone for good
        panel.update(with: Shelf(id: shelf.id, items: []))
        try await wait { isClose(hit(panel, fromRight: 26, fromTop: 165)) }
        try click(try #require(hit(panel, fromRight: 26, fromTop: 165)))
        #expect(closed == 2)
    }

    /// What is around the files belongs to the apps behind.
    @Test func onlyGlassAndFilesCatchClicks() throws {
        _ = NSApplication.shared
        let panel = FloatingShelfPanel(shelf: Shelf(), anchorPoint: NSPoint(x: 500, y: 500))
        panel.contentView?.layoutSubtreeIfNeeded()
        #expect(hit(panel, fromRight: 98, fromTop: 60) == nil)
        #expect(hit(panel, fromRight: 98, fromTop: 165) != nil)
        // The pointer that called the shelf is on its mouth, ready to drop
        #expect(abs(panel.cardFrame.maxY - Tokens.Layout.pocketMouth - 500) <= 1)

        panel.update(with: Shelf(items: [link(0)]))
        panel.contentView?.layoutSubtreeIfNeeded()
        #expect(isPile(hit(panel, fromRight: 98, fromTop: 60)))
        #expect(hit(panel, fromRight: 10, fromTop: 20) == nil)
    }

    @Test func pileShowsThreeFilesAtMostAndKeepsTheFirstInFront() {
        for count in 0...3 { #expect(PocketPileView.placements(count: count).count == count) }
        let pile = PocketPileView(frame: NSRect(x: 0, y: 0, width: Tokens.Layout.floatingWidth, height: Tokens.Layout.floatingHeight))
        let items = (0..<5).map(link)
        pile.update(items: items, scale: 2, falling: false)
        #expect(pile.shownItems.map(\.id) == items.prefix(3).map(\.id))
        pile.update(items: [items[0]], scale: 2, falling: false)
        #expect(pile.shownItems.map(\.id) == [items[0].id])
        pile.update(items: [], scale: 2, falling: false)
        #expect(pile.shownItems.isEmpty)
    }

    @Test func shortTitleDropsOnlyAFileExtension() {
        let file = ShelfItem(kind: .file(url: URL(filePath: "/tmp/Devis mariage.pdf"), isDirectory: false, isManagedTemporary: false), displayName: "Devis mariage.pdf", byteSize: 1)
        #expect(Shelf(items: [file]).shortTitle == "Devis mariage")
        var named = Shelf(items: [file]); named.customName = "v1.2"
        #expect(named.shortTitle == "v1.2")
        #expect(Shelf(items: [link(1)]).shortTitle == "Lien 1")
        #expect(ShelfPocketCell.meta(for: Shelf(items: [file], closedAt: Date())) == "PDF · à l'instant")
    }
}
