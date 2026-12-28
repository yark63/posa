import AppKit
import SwiftUI

/// Outline of the pocket: tighter corners at the mouth than at the bottom, all continuous.
@MainActor
enum PocketShape {
    static func path(in rect: CGRect, top: CGFloat, bottom: CGFloat) -> CGPath {
        // SwiftUI counts from the top, AppKit layers from the bottom: the radii are given upside down
        UnevenRoundedRectangle(
            topLeadingRadius: bottom, bottomLeadingRadius: top, bottomTrailingRadius: top, topTrailingRadius: bottom, style: .continuous
        ).path(in: rect).cgPath
    }

    private static var masks: [String: NSImage] = [:]

    /// Stretchable mask for the glass. Whole-point radii only, so an opening shelf reuses a dozen tiny images.
    static func mask(top: CGFloat, bottom: CGFloat) -> NSImage {
        let key = "\(top)-\(bottom)"
        if let known = masks[key] { return known }
        // A continuous corner takes about 1.53 times its radius
        let topCap = ceil(top * 1.6), bottomCap = ceil(bottom * 1.6), side = max(topCap, bottomCap)
        let image = NSImage(size: NSSize(width: side * 2 + 1, height: topCap + bottomCap + 1), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.addPath(path(in: rect, top: top, bottom: bottom))
            context.setFillColor(.black)
            context.fillPath()
            return true
        }
        image.capInsets = NSEdgeInsets(top: topCap, left: side, bottom: bottomCap, right: side)
        image.resizingMode = .stretch
        masks[key] = image
        return image
    }
}

/// Piece of Liquid Glass cut to the pocket's outline: its front (which opens into the detail view) and its back.
@MainActor
class PocketGlassView: NSVisualEffectView {
    private let washLayer = CAShapeLayer()
    private let tintLayer = CAShapeLayer()
    private let rimLayer = CAShapeLayer()
    private let topHighlightLayer = CALayer()
    private var topRadius: CGFloat = 0
    private var bottomRadius: CGFloat = 0
    private var shelfColor: ShelfColor?
    private var isLit = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = Tokens.Material.surfaceGlass
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.insertSublayer(washLayer, at: 0)
        layer?.insertSublayer(tintLayer, at: 1)
        layer?.addSublayer(topHighlightLayer)
        rimLayer.fillColor = nil
        layer?.addSublayer(rimLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func setCorners(top: CGFloat, bottom: CGFloat) {
        let top = top.rounded(), bottom = bottom.rounded()
        guard top != topRadius || bottom != bottomRadius else { return }
        (topRadius, bottomRadius) = (top, bottom)
        maskImage = PocketShape.mask(top: top, bottom: bottom)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let outline = PocketShape.path(in: bounds, top: topRadius, bottom: bottomRadius)
        for shape in [washLayer, tintLayer] {
            shape.frame = bounds
            shape.path = outline
        }
        let half = rimLayer.lineWidth / 2
        rimLayer.frame = bounds
        rimLayer.path = PocketShape.path(in: bounds.insetBy(dx: half, dy: half), top: topRadius - half, bottom: bottomRadius - half)
        topHighlightLayer.frame = CGRect(x: topRadius, y: bounds.height - 1.5, width: max(0, bounds.width - topRadius * 2), height: 1)
        CATransaction.commit()
    }

    /// `isLit`: files are held above, ready to be dropped.
    func applyGlass(color: ShelfColor?, isLit: Bool) {
        shelfColor = color
        self.isLit = isLit
        let opaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        state = opaque ? .inactive : .active
        effectiveAppearance.performAsCurrentDrawingAppearance {
            washLayer.fillColor = (opaque ? Tokens.Color.surfaceReducedTransparency : Tokens.Color.glassWash).cgColor
            tintLayer.fillColor = color.map { Tokens.shelfTint($0).withAlphaComponent(Tokens.Layout.shelfTintOpacity).cgColor }
            topHighlightLayer.isHidden = opaque
            topHighlightLayer.backgroundColor = Tokens.Color.glassTopHighlight.cgColor
            rimLayer.lineWidth = isLit || color != nil ? 1.75 : 1
            rimLayer.strokeColor = (isLit ? Tokens.Color.accentActive : color.map { Tokens.shelfTint($0) } ?? Tokens.Color.borderGlass).cgColor
        }
        needsLayout = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyGlass(color: shelfColor, isLit: isLit)
    }
}

/// The files sticking out of the pocket: up to three, fanned out, the first one in front.
/// The front of the pocket is drawn above and hides their lower part.
@MainActor
final class PocketPileView: NSView {
    struct Placement: Equatable {
        var x: CGFloat, y: CGFloat   // offset of the card from its place, points, up is positive
        var angle: CGFloat           // degrees, clockwise

        func mixed(with other: Placement, _ p: CGFloat) -> Placement {
            Placement(x: x + (other.x - x) * p, y: y + (other.y - y) * p, angle: angle + (other.angle - angle) * p)
        }
    }

    /// Where the cards rest and where they go under the pointer: front, left, right.
    static func placements(count: Int) -> [(rest: Placement, hover: Placement)] {
        switch count {
        case 0: []
        case 1: [(.init(x: 0, y: -6, angle: -4), .init(x: 0, y: 4, angle: -4))]
        case 2: [
            (.init(x: 14, y: -10, angle: 4), .init(x: 16, y: 4, angle: 5)),
            (.init(x: -22, y: -14, angle: -10), .init(x: -32, y: -14, angle: -15))
        ]
        default: [
            (.init(x: 0, y: -10, angle: 3), .init(x: 0, y: 4, angle: 3)),
            (.init(x: -28, y: -19, angle: -11), .init(x: -38, y: -18, angle: -16)),
            (.init(x: 30, y: -21, angle: 14), .init(x: 40, y: -20, angle: 19))
        ]
        }
    }

    private var cards: [PocketCard] = []
    private var trackingArea: NSTrackingArea?
    private var mouseDownPoint: NSPoint?
    private lazy var spring = ViewSpringDriver(hostView: self)

    var onBeginStackDrag: ((NSEvent) -> Void)?
    var onSingleClick: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    var menuProvider: (() -> NSMenu?)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        spring.register("fan", initial: 0, stiffness: 320, damping: 32, epsilon: 0.002)
        spring.register("fall", initial: 1, stiffness: 190, damping: 27, epsilon: 0.002)
        spring.onFrame = { [weak self] in self?.placeCards() }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Fichiers de l'étagère")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    /// `falling`: the cards that were not there yet drop in from above.
    func update(items: [ShelfItem], scale: CGFloat, falling: Bool) {
        let shown = Array(items.prefix(3))
        toolTip = shown.isEmpty ? nil : "Glisse pour tout sortir · Clique pour voir chaque élément"
        guard shown.map(\.id) != cards.map(\.item.id) else { return }

        let old = Dictionary(uniqueKeysWithValues: cards.map { ($0.item.id, $0) })
        let targets = Self.placements(count: shown.count)
        cards = shown.enumerated().map { index, item in
            let card = old[item.id] ?? makeCard(for: item, scale: scale)
            card.isFalling = falling && old[item.id] == nil
            card.start = old[item.id] == nil ? targets[index].rest : card.current
            return card
        }
        for (id, card) in old where !shown.contains(where: { $0.id == id }) { card.layer.removeFromSuperlayer() }
        // Last one first: the front card ends up on top
        for (depth, card) in cards.reversed().enumerated() {
            card.layer.zPosition = CGFloat(depth)
            if card.layer.superlayer == nil { layer?.addSublayer(card.layer) }
        }
        applyColors()
        if falling {
            spring.snap("fall", to: 0)
            spring.animate("fall", to: 1)
        } else {
            spring.snap("fall", to: 1)
        }
        placeCards()
    }

    override func layout() {
        super.layout()
        placeCards()
    }

    private func makeCard(for item: ShelfItem, scale: CGFloat) -> PocketCard {
        let card = PocketCard(item: item, scale: scale)
        card.onPreview = { [weak self] in
            self?.placeCards()
            self?.applyColors()
        }
        return card
    }

    /// The files shown, front one first.
    var shownItems: [ShelfItem] { cards.map(\.item) }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            cards.forEach { $0.applyColors(dark: effectiveAppearance.isDark) }
        }
    }

    private func placeCards() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let fan = spring.value(for: "fan"), fall = max(0, min(1, spring.value(for: "fall")))
        let targets = Self.placements(count: cards.count)
        for (index, card) in cards.enumerated() {
            let target = targets[index].rest.mixed(with: targets[index].hover, fan)
            // The ones behind first, the front one last
            let start = CGFloat((index + cards.count - 1) % max(1, cards.count)) * 0.16
            let p = card.isFalling ? max(0, min(1, (fall - start) / (1 - start))) : fall
            card.current = card.start.mixed(with: target, p)
            card.place(in: bounds, drop: card.isFalling ? Tokens.Layout.pocketDropHeight * (1 - p) : 0)
            card.layer.opacity = card.isFalling ? Float(min(1, p * 3)) : 1
        }
    }

    // MARK: - Pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { spring.animate("fan", to: 1) }
    override func mouseExited(with event: NSEvent) { spring.animate("fan", to: 0) }

    /// Only the cards answer: what is around them belongs to the apps behind.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHiddenOrHasHiddenAncestor else { return nil }
        let local = convert(point, from: superview)
        return cards.contains { $0.covers(local) } ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }
    override func accessibilityPerformPress() -> Bool { onSingleClick?(); return true }

    override func mouseDown(with event: NSEvent) { mouseDownPoint = convert(event.locationInWindow, from: nil) }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint else { return }
        let current = convert(event.locationInWindow, from: nil)
        guard hypot(current.x - start.x, current.y - start.y) >= 5 else { return }
        mouseDownPoint = nil
        onBeginStackDrag?(event)
    }

    override func mouseUp(with event: NSEvent) {
        guard mouseDownPoint != nil else { return }
        mouseDownPoint = nil
        if event.clickCount == 2 { onDoubleClick?() } else { onSingleClick?() }
    }
}

/// One file, as a small print. Photos fill it, pages keep their proportions, the rest shows its icon.
/// Plain layers, not views: AppKit straightens the tilt of a view's own layer whenever it lays it out.
@MainActor
private final class PocketCard {
    private typealias Layout = Tokens.Layout

    let item: ShelfItem
    let layer = CALayer()
    var isFalling = false
    var start = PocketPileView.Placement(x: 0, y: 0, angle: 0)
    var current = PocketPileView.Placement(x: 0, y: 0, angle: 0)
    var onPreview: (() -> Void)?

    private let clip = CALayer()
    private let picture = CALayer()
    private let badge = CATextLayer()
    private var size = CGSize(width: Layout.pocketCardWidth, height: Layout.pocketCardHeight)
    private var ratio: CGFloat = 1
    private var hasPreview = false
    /// Icon of a link or a text, colored by `applyColors`: in a layer it would stay black.
    private var symbol: NSImage?

    init(item: ShelfItem, scale: CGFloat) {
        self.item = item
        layer.shadowColor = .black
        layer.shadowRadius = 6
        layer.shadowOffset = CGSize(width: 0, height: -3)

        clip.cornerRadius = Layout.pocketCardRadius
        clip.cornerCurve = .continuous
        clip.masksToBounds = true
        clip.allowsEdgeAntialiasing = true
        // Drawn once, then tilted as a whole: smooth edges at any angle
        clip.shouldRasterize = true
        clip.rasterizationScale = scale
        layer.addSublayer(clip)
        picture.masksToBounds = true
        clip.addSublayer(picture)

        badge.font = Tokens.Typography.rounded(ofSize: 8.5, weight: .semibold)
        badge.fontSize = 8.5
        badge.alignmentMode = .center
        badge.contentsScale = scale
        badge.string = item.fileExtensionLabel
        badge.truncationMode = .end
        badge.isHidden = item.isImageFile
        clip.addSublayer(badge)

        ThumbnailLoader.shared.loadThumbnail(for: item, pointSize: size, scale: scale) { [weak self] in self?.show($0, isPreview: $1) }
    }

    private func show(_ image: NSImage, isPreview: Bool) {
        var wanted = CGRect(origin: .zero, size: size)
        guard let bitmap = image.cgImage(forProposedRect: &wanted, context: nil, hints: nil) else { return }
        hasPreview = isPreview
        symbol = image.isTemplate ? image : nil
        picture.contents = bitmap
        ratio = CGFloat(bitmap.width) / CGFloat(max(1, bitmap.height))
        badge.isHidden = isPreview || item.isImageFile
        // A tall page narrows its card; a wide one keeps the full card, or it would not reach the pocket
        if isPreview, !item.isImageFile, ratio < 1 {
            size.width = max(Layout.pocketCardWidth * 0.72, min(Layout.pocketCardWidth, size.height * ratio))
        }
        onPreview?()
    }

    /// Centers the card at its place, tilted, `drop` points above it.
    func place(in area: CGRect, drop: CGFloat) {
        let bounds = CGRect(origin: .zero, size: size)
        layer.bounds = bounds
        layer.position = CGPoint(x: area.midX + current.x, y: area.maxY - Layout.pocketCardTop - Layout.pocketCardHeight / 2 + current.y + drop)
        layer.transform = CATransform3DMakeRotation(-current.angle * .pi / 180, 0, 0, 1)
        layer.shadowPath = CGPath(roundedRect: bounds, cornerWidth: Layout.pocketCardRadius, cornerHeight: Layout.pocketCardRadius, transform: nil)
        clip.frame = bounds
        badge.frame = CGRect(x: 4, y: size.height - 90, width: size.width - 8, height: 12)
        if !hasPreview {
            // In the part that sticks out of the pocket
            picture.frame = CGRect(x: (size.width - 54) / 2, y: size.height - 74, width: 54, height: 54)
            picture.contentsGravity = .resizeAspect
        } else if !item.isImageFile, ratio >= 1 {
            let width = size.width - 12, height = width / ratio
            picture.frame = CGRect(x: 6, y: size.height - 6 - height, width: width, height: height)
            picture.contentsGravity = .resizeAspect
        } else {
            picture.frame = bounds
            picture.contentsGravity = .resizeAspectFill
        }
    }

    /// `point` in the pile: turned back by the card's angle, then compared with its straight outline.
    func covers(_ point: CGPoint) -> Bool {
        let angle = current.angle * .pi / 180, dx = point.x - layer.position.x, dy = point.y - layer.position.y
        return abs(dx * cos(angle) - dy * sin(angle)) <= size.width / 2 && abs(dx * sin(angle) + dy * cos(angle)) <= size.height / 2
    }

    func applyColors(dark: Bool) {
        clip.backgroundColor = Tokens.Color.frontCardSurface.cgColor
        clip.borderWidth = item.isImageFile ? Layout.pocketCardEdge : 0.75
        clip.borderColor = (item.isImageFile ? Tokens.Color.pocketCardEdge : Tokens.Color.stackCardBorder).cgColor
        badge.foregroundColor = Tokens.Color.inkSecondary.cgColor
        if symbol != nil { picture.contents = tintedSymbol() }
        layer.shadowOpacity = dark ? 0.45 : 0.22
    }

    private func tintedSymbol() -> CGImage? {
        // The color is settled now: a layer draws its image later, outside the current appearance
        let ink = NSColor(cgColor: Tokens.Color.inkSecondary.cgColor) ?? .gray
        var wanted = CGRect(x: 0, y: 0, width: 54, height: 54)
        return symbol?.withSymbolConfiguration(.init(paletteColors: [ink]))?.cgImage(forProposedRect: &wanted, context: nil, hints: nil)
    }
}
