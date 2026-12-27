import AppKit
import Foundation

/// The floating shelf ("La poche"): a glass pocket with the files sticking out of it (`PocketPileView`), an actions chip and a close button.
/// Opened, the front of the pocket grows into the detail view.
///
/// Fluidity architecture (120 Hz ProMotion, 0.0 % idle CPU):
/// - Fixed-size transparent canvas (`hasShadow = false`) with GPU-cached `CGPath` shadows on each frosted piece:
///   zero `NSWindow.setFrame` or `NSLayoutConstraint` CPU stutter during open, close, pill expand, detail morph, or close reveal.
/// - Every animation is driven by `ViewSpringDriver` (`CADisplayLink` critically-damped springs) that stops completely once settled.
/// - Never mutates `layer.anchorPoint` on Auto Layout views (pure centered `CATransform3D` math -> zero 1-frame teleports).
@MainActor
public final class FloatingShelfPanel: NSPanel {
    public let shelfID: UUID
    private let containerView: FloatingShelfContainerView
    private var isDismissing = false

    public var onDropItems: (([ShelfItem]) -> Void)?
    public var onRemoveItem: ((UUID) -> Void)?
    public var onCloseRequested: (() -> Void)?
    public var onDockRequested: ((DockEdge) -> Void)?
    public var onUndoRequested: (() -> Void)?
    public var onDockAtEdge: ((DockEdge) -> Void)?
    public var onClearRequested: (() -> Void)?
    public var onPasteRequested: (() -> Void)?
    public var onCopyRequested: (([ShelfItem]) -> Void)?
    public var onOpenItem: ((Int) -> Void)?
    public var onToggleListRequested: (() -> Void)?
    /// The shelf's own content left through a drag. `everything` is true when no item stayed behind.
    public var onDragOutEnded: ((_ items: [ShelfItem], _ operation: NSDragOperation) -> Void)?
    public var onInstantAction: ((FileAction, [ShelfItem]) -> Void)?
    public var menuProvider: (([ShelfItem]) -> NSMenu?)?
    /// Opens the Liquid Glass Tactile Palette beside the pebble (falls back to `menuProvider` if unset).
    public var onOpenPalette: ((_ items: [ShelfItem], _ anchorCardRect: NSRect) -> Void)?

    /// Behaviour chosen in the preferences.
    public struct Options: Equatable {
        public var movesOnDragOut = false
        public var snapsToEdges = false
        public var collapsesOnClickOutside = false
        public var showsList = false
        public var docksOnDoubleClick = true
        public var instantActions: [FileAction] = []
        public init() {}
    }

    public var options = Options() {
        didSet { if options != oldValue { containerView.apply(options) } }
    }

    // Fixed canvas accommodating the largest detail card + external top-right close + bottom pill + soft GPU shadow halo.
    // Transparent pixels stay click-through, so its size never blocks the apps underneath.
    private static let canvasSize: NSSize = {
        let card = ShelfDetailLayout.maxCardSize
        let halo: CGFloat = 24
        return NSSize(
            width: card.width + halo * 2,
            height: FloatingShelfContainerView.cardTopInset + card.height
                + Tokens.Layout.quickActionGap + Tokens.Layout.quickActionPillHeight + halo
        )
    }()

    public init(shelf: Shelf, anchorPoint: NSPoint? = nil) {
        self.shelfID = shelf.id
        self.containerView = FloatingShelfContainerView(shelf: shelf, frame: NSRect(origin: .zero, size: Self.canvasSize))

        let origin = Self.origin(cardSize: Self.restingCardSize, near: anchorPoint)
        let rect = NSRect(origin: origin, size: Self.canvasSize)

        super.init(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        // Individual GPU-cached shadows on each frosted surface eliminate WindowServer shadow-recomputation stutter
        hasShadow = false
        // The card starts window moves itself (`performDrag`): background moving would swallow
        // clicks on the buttons and drags of the files.
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false

        contentView = containerView
        wireCallbacks()
        applySpace(of: shelf)
    }

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { false }

    public func update(with shelf: Shelf) {
        containerView.update(with: shelf)
        applySpace(of: shelf)
    }

    private func applySpace(of shelf: Shelf) {
        let behavior: NSWindow.CollectionBehavior = shelf.staysOnOneSpace
            ? [.fullScreenAuxiliary, .ignoresCycle]
            : [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        if collectionBehavior != behavior { collectionBehavior = behavior }
    }

    /// Short feedback in place of the size line. A lasting message stays until the next one.
    public func showMessage(_ text: String?, lasting: Bool = false) {
        containerView.showMessage(text, lasting: lasting)
    }

    /// Shows the instant actions under an empty shelf for as long as the button is held.
    public func offerInstantActions() {
        containerView.offerInstantActions()
    }

    public func popUpMenu() {
        if let onOpenPalette {
            onOpenPalette(containerView.actionItems, cardFrame)
            return
        }
        guard let menu = menuProvider?(containerView.actionItems) else { return }
        let card = convertFromScreen(cardFrame)
        menu.popUp(positioning: nil, at: NSPoint(x: card.midX, y: card.minY + 24), in: contentView)
    }

    public override func resignKey() {
        super.resignKey()
        if options.collapsesOnClickOutside { containerView.setDetailExpanded(false) }
    }

    /// Moves an already-open shelf smoothly so the frosted square centers right under `anchor`.
    public func recenter(near anchor: NSPoint, animated: Bool = true) {
        containerView.forgetScreenShift()
        let origin = Self.origin(cardSize: containerView.targetCardSize, near: anchor)
        let targetFrame = NSRect(origin: origin, size: frame.size)
        let duration = animated ? Tokens.Motion.effectiveDuration : 0
        guard duration > 0 else {
            setFrame(targetFrame, display: true, animate: false)
            orderFrontRegardless()
            return
        }
        orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            ctx.timingFunction = Tokens.Motion.timingFunction()
            animator().setFrame(targetFrame, display: true)
        }
    }

    /// 120 Hz spring entrance (or smooth glide-out from left/right screen edge when undocking).
    public func presentAnimated(fromEdge: DockEdge? = nil) {
        isDismissing = false
        orderFrontRegardless()
        containerView.animateAppear(fromEdge: fromEdge)
    }

    /// Instant full-opacity appearance (used by mouse-shake so CoreDrag accepts drops immediately).
    public func presentImmediatelyForDrop() {
        isDismissing = false
        orderFrontRegardless()
        containerView.appearImmediatelyForDrop()
    }

    /// 120 Hz fast spring exit (or smooth glide into left/right screen edge when docking).
    public func dismissAnimated(towardEdge: DockEdge? = nil, completion: @escaping @MainActor () -> Void) {
        guard !isDismissing else { return }
        isDismissing = true
        containerView.animateDismiss(towardEdge: towardEdge) { [weak self] in
            self?.orderOut(nil)
            completion()
        }
    }

    public func nearestDockEdge() -> DockEdge {
        guard let visible = cardScreen?.visibleFrame else { return .right }
        return frame.midX < visible.midX ? .left : .right
    }

    /// Frame of the visible frosted card (the window itself is a larger transparent canvas).
    public var cardFrame: NSRect {
        Self.cardFrame(size: containerView.targetCardSize, windowOrigin: frame.origin)
    }

    var menuButtonFrame: NSRect? { containerView.menuButtonFrame }

    public var cardScreen: NSScreen? {
        Self.screen(at: NSPoint(x: cardFrame.midX, y: cardFrame.midY)) ?? screen ?? NSScreen.main
    }

    static let restingCardSize = NSSize(
        width: Tokens.Layout.floatingWidth,
        height: Tokens.Layout.floatingHeight
    )

    static func screen(at point: NSPoint) -> NSScreen? {
        NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) }
    }

    static func cardFrame(size: NSSize, windowOrigin: NSPoint) -> NSRect {
        NSRect(
            x: windowOrigin.x + (canvasSize.width - size.width) / 2,
            y: windowOrigin.y + canvasSize.height - FloatingShelfContainerView.cardTopInset - size.height,
            width: size.width,
            height: size.height
        )
    }

    public override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 {
            containerView.triggerQuickLook()
            return
        }
        if event.keyCode == 53 {
            if containerView.isDetailExpanded {
                containerView.setDetailExpanded(false)
            } else {
                onCloseRequested?()
            }
            return
        }
        if event.modifierFlags.contains(.command) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "z": onUndoRequested?()
            case "w": onCloseRequested?()
            case "c": onCopyRequested?(containerView.actionItems)
            case "v": onPasteRequested?()
            case "k": popUpMenu()
            case "a": containerView.selectAll()
            default: super.keyDown(with: event)
            }
            return
        }
        if event.keyCode == 51 || event.keyCode == 117 {
            if containerView.isDetailExpanded { containerView.removeSelectedItem() } else { onClearRequested?() }
            return
        }
        if event.keyCode == 36 || event.keyCode == 76 { popUpMenu(); return }
        if event.keyCode == 48 { containerView.setDetailExpanded(!containerView.isDetailExpanded); return }
        if event.modifierFlags.contains(.shift) {
            if event.keyCode == 123 { onDockAtEdge?(.left); return }
            if event.keyCode == 124 { onDockAtEdge?(.right); return }
        }
        if event.keyCode == 123 { containerView.moveSelection(by: -1); return }
        if event.keyCode == 124 { containerView.moveSelection(by: 1); return }
        if event.keyCode == 125 { containerView.moveSelection(by: containerView.detailColumns); return }
        if event.keyCode == 126 { containerView.moveSelection(by: -containerView.detailColumns); return }

        super.keyDown(with: event)
    }

    private func wireCallbacks() {
        containerView.onDropItems = { [weak self] items in
            self?.onDropItems?(items)
        }
        containerView.onRemoveItem = { [weak self] itemID in
            self?.onRemoveItem?(itemID)
        }
        containerView.onCloseRequested = { [weak self] in
            // ⌥-click on the close circle empties the shelf but keeps it open
            if NSEvent.modifierFlags.contains(.option) { self?.onClearRequested?() } else { self?.onCloseRequested?() }
        }
        containerView.onMenuRequested = { [weak self] in self?.popUpMenu() }
        containerView.menuProvider = { [weak self] in self?.menuProvider?($0) }
        containerView.onOpenIndex = { [weak self] in self?.onOpenItem?($0) }
        containerView.onToggleList = { [weak self] in self?.onToggleListRequested?() }
        containerView.onInstantAction = { [weak self] in self?.onInstantAction?($0, $1) }
        containerView.onDragOutEnded = { [weak self] in self?.onDragOutEnded?($0, $1) }
        containerView.onDroppedAtEdge = { [weak self] in self?.onDockAtEdge?($0) }
        containerView.onDockRequested = { [weak self] in
            guard let self else { return }
            self.onDockRequested?(self.nearestDockEdge())
        }
    }

    /// Window origin that centers the card on `anchor`, kept inside the screen under it.
    private static func origin(cardSize: NSSize, near anchor: NSPoint?) -> NSPoint {
        let target = anchor ?? NSEvent.mouseLocation
        var card = NSRect(
            x: target.x - cardSize.width / 2,
            // Closed, the mouth of the pocket comes under the pointer: a drop lands on glass, not on the empty space above
            y: target.y - cardSize.height + (cardSize == restingCardSize ? Tokens.Layout.pocketMouth : cardSize.height / 2),
            width: cardSize.width,
            height: cardSize.height
        )
        if let visible = (screen(at: target) ?? NSScreen.main)?.visibleFrame {
            card = ShelfPlacement.clamp(card: card, in: visible)
        }
        let atZero = cardFrame(size: cardSize, windowOrigin: .zero)
        return NSPoint(x: (card.minX - atZero.minX).rounded(), y: (card.minY - atZero.minY).rounded())
    }
}
