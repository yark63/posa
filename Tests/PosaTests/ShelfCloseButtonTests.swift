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

    @Test func closeStaysInTheCornerInEveryState() async throws {
        _ = NSApplication.shared
        var closed = 0
        let shelf = Shelf(items: (0..<3).map(link))
        let panel = FloatingShelfPanel(shelf: shelf, anchorPoint: NSPoint(x: 500, y: 500))
        panel.onCloseRequested = { closed += 1 }
        panel.alphaValue = 0
        panel.presentImmediatelyForDrop()
        defer { panel.orderOut(nil) }
        panel.contentView?.layoutSubtreeIfNeeded()

        #expect(isClose(hit(panel, fromRight: 20, fromTop: 20)))
        #expect(isClose(hit(panel, fromRight: 34, fromTop: 6)))
        #expect(!isClose(hit(panel, fromRight: 82, fromTop: 20)))

        // Open view: it used to have no close button at all
        try click(try #require(hit(panel, fromRight: 82, fromTop: 110)))
        try await Task.sleep(for: .seconds(1))
        let opened = hit(panel, fromRight: 22, fromTop: 24)
        #expect(isClose(opened))
        try click(try #require(opened))
        #expect(closed == 1)

        // Emptied from the open view: it used to be gone for good
        panel.update(with: Shelf(id: shelf.id, items: []))
        try await Task.sleep(for: .seconds(1))
        try click(try #require(hit(panel, fromRight: 20, fromTop: 20)))
        #expect(closed == 2)
    }

    @Test func geometryClearsTheRoundCorner() {
        typealias L = Tokens.Layout
        // Same right edge as the preview, and clear of both the rounded corner and the preview
        #expect(L.closeButtonCenter - L.closeButtonSize / 2 == L.floatingPadding)
        #expect(L.closeButtonCenter + L.closeButtonSize / 2 < L.handleBarHeight)
        let toCorner = (L.floatingCornerRadius - L.closeButtonCenter) * 2.0.squareRoot()
        #expect(L.floatingCornerRadius - toCorner - L.closeButtonSize / 2 >= 5)
    }

    @Test func shortTitleDropsOnlyAFileExtension() {
        let file = ShelfItem(kind: .file(url: URL(filePath: "/tmp/Devis mariage.pdf"), isDirectory: false, isManagedTemporary: false), displayName: "Devis mariage.pdf", byteSize: 1)
        #expect(Shelf(items: [file]).shortTitle == "Devis mariage")
        var named = Shelf(items: [file]); named.customName = "v1.2"
        #expect(named.shortTitle == "v1.2")
        #expect(Shelf(items: [link(1)]).shortTitle == "Lien 1")
        #expect(ShelfPebbleCell.meta(for: Shelf(items: [file], closedAt: Date())) == "PDF · à l'instant")
    }
}
