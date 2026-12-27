import CoreGraphics
import Testing
@testable import PosaCore

@Suite("ShelfDetailLayout")
struct ShelfDetailLayoutTests {

    @Test("The card grows with the number of items, up to 5 columns")
    func growsWithItemCount() {
        let columns = [2, 4, 5, 9, 10, 16, 17, 25, 60].map { ShelfDetailLayout(count: $0).columns }
        #expect(columns == [2, 2, 3, 3, 4, 4, 5, 5, 5])

        var previous = CGSize.zero
        for count in 2...60 {
            let size = ShelfDetailLayout(count: count).cardSize
            #expect(size.width >= previous.width)
            #expect(size.width >= Tokens.Layout.floatingWidth && size.height >= Tokens.Layout.floatingHeight)
            #expect(size.width <= ShelfDetailLayout.maxCardSize.width && size.height <= ShelfDetailLayout.maxCardSize.height)
            previous = size
        }
    }

    @Test("Every tile is fully visible without scrolling up to 25 items")
    func tilesFitInsideCard() {
        for count in 2...25 {
            let layout = ShelfDetailLayout(count: count)
            #expect(!layout.needsScrolling)
            let viewportHeight = layout.cardSize.height - Tokens.Layout.detailPadding * 2
                - Tokens.Layout.detailHeaderHeight - Tokens.Layout.detailHeaderGap
            var frames: [CGRect] = []
            for index in 0..<count {
                let frame = CGRect(
                    origin: layout.tileOrigin(at: index),
                    size: CGSize(width: Tokens.Layout.tileSide, height: Tokens.Layout.tileSide)
                )
                #expect(frame.minX >= 0 && frame.maxX <= layout.contentSize.width)
                #expect(frame.minY >= 0 && frame.maxY <= viewportHeight)
                #expect(!frames.contains { $0.intersects(frame) })
                frames.append(frame)
            }
        }
        #expect(ShelfDetailLayout(count: 26).needsScrolling)
    }

    @Test("Expanding near a screen corner keeps the card, close circle and pill on screen")
    func staysOnScreen() {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let size = ShelfDetailLayout.maxCardSize
        for origin in [CGPoint(x: -300, y: -300), CGPoint(x: 1400, y: 860), CGPoint(x: 500, y: 300)] {
            let card = ShelfPlacement.clamp(card: CGRect(origin: origin, size: size), in: visible)
            #expect(card.minX >= 0 && card.maxX <= visible.maxX)
            #expect(card.maxY + Tokens.Layout.closeButtonGap + Tokens.Layout.closeButtonSize <= visible.maxY)
            #expect(card.minY - Tokens.Layout.quickActionGap - Tokens.Layout.quickActionPillHeight >= 0)
        }
        let inside = CGRect(origin: CGPoint(x: 500, y: 300), size: size)
        #expect(ShelfPlacement.clamp(card: inside, in: visible) == inside)
    }
}
