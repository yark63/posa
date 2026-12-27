import AppKit
import Testing
@testable import PosaCore

@MainActor
struct StatusBarMenuTests {
    private typealias Layout = Tokens.Layout

    private func shelf(items count: Int, age: TimeInterval = 240, name: String? = nil) -> Shelf {
        let items = (0..<count).map { index in
            ShelfItem(kind: .webURL(url: URL(string: "https://example.com/\(index)")!, title: nil), displayName: "Lien \(index)", byteSize: 0)
        }
        var shelf = Shelf(items: items, closedAt: Date(timeIntervalSinceNow: -age))
        shelf.customName = name
        return shelf
    }

    private func menu(_ shelves: [Shelf]) -> StatusBarPopoverRootView {
        let controller = StatusBarController()
        controller.recentShelvesProvider = { shelves }
        return controller.makePopoverRootView() as! StatusBarPopoverRootView
    }

    private func cells(in view: NSView) -> [ShelfPocketCell] {
        view.subviews.flatMap { ($0 as? ShelfPocketCell).map { [$0] } ?? cells(in: $0) }
    }

    @Test func geometryIsConcentricAndExact() {
        // The mouth of the pocket is tighter than its bottom, and its front covers the foot of every file
        #expect(Layout.menuPocketTopRadius < Layout.menuPocketBottomRadius)
        #expect(Layout.menuCellHeight - Layout.menuCardHeight < Layout.menuPocketFrontHeight)
        let columns = CGFloat(Layout.menuColumns)
        #expect(columns * Layout.menuCellWidth + (columns - 1) * Layout.menuColumnGap + 2 * Layout.menuPadding == Layout.menuWidth)
    }

    @Test func menuNeverOverflowsAndShowsAtMostSixShelves() {
        for count in [0, 1, 2, 3, 5, 8] {
            let view = menu((0..<count).map { _ in shelf(items: 2) })
            #expect(cells(in: view).count == min(count, 6))
            // Smallest width the content accepts: beyond the menu's own, it would push the right margin
            #expect(view.fittingSize.width <= Layout.menuWidth, "\(count) shelves: \(view.fittingSize.width)")
            #expect(view.frame.width == Layout.menuWidth)
        }
    }

    @Test func detailDoesNotRepeatTheName() {
        #expect(!ShelfPocketCell.meta(for: shelf(items: 3)).contains("3"))
        #expect(ShelfPocketCell.meta(for: shelf(items: 3, name: "Camille")).hasPrefix("3 · "))
        #expect(ShelfPocketCell.meta(for: shelf(items: 1, age: 5)) == "à l'instant")
    }

    @Test func crossForgetsAndPhotoOpens() throws {
        var opened = 0, forgotten = 0
        let cell = ShelfPocketCell(shelf: shelf(items: 1), onOpen: { opened += 1 }, onForget: { forgotten += 1 })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 84, height: 106), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = cell
        cell.layoutSubtreeIfNeeded()

        func click(_ down: NSPoint, _ up: NSPoint) throws {
            func event(_ type: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
                try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            }
            cell.mouseDown(with: try event(.leftMouseDown, down))
            cell.mouseUp(with: try event(.leftMouseUp, up))
        }
        cell.mouseEntered(with: try #require(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)))
        let cross = NSPoint(x: 75, y: 95), photo = NSPoint(x: 30, y: 60)

        try click(photo, photo)
        #expect(opened == 1 && forgotten == 0)
        try click(cross, cross)
        #expect(opened == 1 && forgotten == 1)
        try click(photo, cross)
        try click(cross, photo)
        #expect(opened == 1 && forgotten == 1)
    }
}
