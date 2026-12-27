import CoreGraphics
import Foundation

/// Pure geometry of the spread-out detail view: the card grows with the number of items
/// (2 columns up to 4 items, 3 up to 9, 4 up to 16, then 5) and scrolls only past 25.
/// The list version shows one named row per item, and scrolls past 9.
public struct ShelfDetailLayout: Equatable, Sendable {
    public static let maxColumns = 5
    public static let maxVisibleRows = 5
    public static let maxVisibleListRows = 9

    public let isList: Bool
    public let columns: Int
    public let rows: Int
    /// Size of the whole frosted card.
    public let cardSize: CGSize
    /// Size of the grid content (taller than the viewport only when it scrolls).
    public let contentSize: CGSize
    public let tileSize: CGSize
    private let gap: CGFloat
    private let inset: CGPoint

    private typealias L = Tokens.Layout

    public init(count: Int, list: Bool = false) {
        let items = max(1, count)
        isList = list
        columns = list ? 1 : min(Self.maxColumns, max(2, Int(Double(items).squareRoot().rounded(.up))))
        let tile = list ? CGSize(width: L.listRowWidth, height: L.listRowHeight) : CGSize(width: L.tileSide, height: L.tileSide)
        let gap = list ? L.listGap : L.gridGap
        tileSize = tile
        self.gap = gap
        func span(_ cells: Int, _ side: CGFloat) -> CGFloat { CGFloat(cells) * side + CGFloat(max(0, cells - 1)) * gap }
        rows = (items + columns - 1) / columns

        let gridWidth = span(columns, tile.width)
        let gridHeight = span(rows, tile.height)
        let chromeHeight = L.detailPadding * 2 + L.detailHeaderHeight + L.detailHeaderGap

        // Never smaller than the resting pebble, so opening the stack always reads as growing
        let width = max(L.floatingWidth, gridWidth + L.detailPadding * 2)
        let height = max(L.floatingHeight, span(min(rows, list ? Self.maxVisibleListRows : Self.maxVisibleRows), tile.height) + chromeHeight)
        cardSize = CGSize(width: width, height: height)

        let viewport = CGSize(width: width - L.detailPadding * 2, height: height - chromeHeight)
        contentSize = CGSize(width: viewport.width, height: max(viewport.height, gridHeight))
        inset = CGPoint(
            x: ((viewport.width - gridWidth) / 2).rounded(.down),
            y: list ? 0 : max(0, ((viewport.height - gridHeight) / 2).rounded(.down))
        )
    }

    public var needsScrolling: Bool { rows > (isList ? Self.maxVisibleListRows : Self.maxVisibleRows) }

    /// Top-left origin of a tile, in flipped grid coordinates.
    public func tileOrigin(at index: Int) -> CGPoint {
        CGPoint(
            x: inset.x + CGFloat(index % columns) * (tileSize.width + gap),
            y: inset.y + CGFloat(index / columns) * (tileSize.height + gap)
        )
    }

    /// Largest card the layout can produce (sizes the panel's fixed transparent canvas).
    public static var maxCardSize: CGSize {
        let grid = ShelfDetailLayout(count: maxColumns * maxVisibleRows).cardSize
        let list = ShelfDetailLayout(count: maxVisibleListRows, list: true).cardSize
        return CGSize(width: max(grid.width, list.width), height: max(grid.height, list.height))
    }
}

/// Keeps the frosted card, its close circle (above) and its actions pill (below) on screen.
public enum ShelfPlacement {
    static let margin: CGFloat = 12

    public static func clamp(card: CGRect, in visible: CGRect) -> CGRect {
        let top = Tokens.Layout.closeButtonSize + Tokens.Layout.closeButtonGap + margin
        let bottom = Tokens.Layout.quickActionPillHeight + Tokens.Layout.quickActionGap + margin
        var result = card
        result.origin.x = max(visible.minX + margin, min(card.minX, visible.maxX - margin - card.width))
        // The top edge wins when the screen is too short, so the close circle stays reachable
        result.origin.y = min(max(card.minY, visible.minY + bottom), visible.maxY - top - card.height)
        return result
    }

    /// Where a shelf called by a shake goes: beside the pointer, its mouth at the same height, so the files held
    /// stay visible and one short move drops them in. On the right, or on the left when the screen ends there.
    public static func anchor(besides mouse: CGPoint, cardWidth: CGFloat, in visible: CGRect) -> CGPoint {
        let step = Tokens.Layout.shakeGap + cardWidth / 2
        let fitsRight = mouse.x + step + cardWidth / 2 + margin <= visible.maxX
        return CGPoint(x: mouse.x + (fitsRight ? step : -step), y: mouse.y)
    }

    /// Small correction that brings the card flush with the margin when it is dragged close to a screen edge.
    public static func snapOffset(card: CGRect, in visible: CGRect) -> CGPoint {
        func nearest(_ gaps: [CGFloat]) -> CGFloat {
            gaps.filter { abs($0) <= Tokens.Layout.edgeSnapDistance }.min { abs($0) < abs($1) } ?? 0
        }
        let fitted = CGRect(
            x: visible.minX + margin, y: visible.minY + Tokens.Layout.quickActionPillHeight + Tokens.Layout.quickActionGap + margin,
            width: 0, height: 0
        )
        let top = visible.maxY - margin - Tokens.Layout.closeButtonSize - Tokens.Layout.closeButtonGap
        return CGPoint(
            x: nearest([fitted.minX - card.minX, visible.maxX - margin - card.maxX]),
            y: nearest([fitted.minY - card.minY, top - card.maxY])
        )
    }

    /// Edge under the pointer, unless another screen continues on that side.
    public static func dockEdge(mouse: CGPoint, screens: [CGRect]) -> DockEdge? {
        let reach: CGFloat = 3
        guard let screen = screens.first(where: { $0.insetBy(dx: -1, dy: -1).contains(mouse) }) else { return nil }
        func hasNeighbor(at x: CGFloat) -> Bool { screens.contains { $0 != screen && $0.contains(CGPoint(x: x, y: mouse.y)) } }
        if mouse.x <= screen.minX + reach, !hasNeighbor(at: screen.minX - 10) { return .left }
        if mouse.x >= screen.maxX - reach, !hasNeighbor(at: screen.maxX + 10) { return .right }
        return nil
    }
}
