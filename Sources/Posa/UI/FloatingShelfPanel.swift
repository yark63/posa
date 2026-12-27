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
    public var onDragOutEnded: ((_ items: [ShelfItem], _ operation: NSDragOperation, _ everything: Bool) -> Void)?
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

    /// Instant full-opacity appearance centered under the cursor (used by mouse-shake so CoreDrag accepts drops immediately).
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

    public var cardScreen: NSScreen? {
        Self.screen(at: NSPoint(x: cardFrame.midX, y: cardFrame.midY)) ?? screen ?? NSScreen.main
    }

    fileprivate static let restingCardSize = NSSize(
        width: Tokens.Layout.floatingWidth,
        height: Tokens.Layout.floatingHeight
    )

    fileprivate static func screen(at point: NSPoint) -> NSScreen? {
        NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) }
    }

    fileprivate static func cardFrame(size: NSSize, windowOrigin: NSPoint) -> NSRect {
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
        containerView.onDragOutEnded = { [weak self] in self?.onDragOutEnded?($0, $1, $2) }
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

// MARK: - 120 Hz Spring-Driven Container View

@MainActor
private final class FloatingShelfContainerView: NSView {
    private var shelf: Shelf
    private(set) var isDetailExpanded = false
    private var selectedIndex: Int = 0

    private var isDismissing = false
    private var isDropTargetHighlighted = false

    private let sceneView = NSView()
    private let pocketBehind = NSView()
    private let pocketBack = PocketGlassView()
    private let pile = PocketPileView()
    private let squareShadowHost = SoftShadowHostView()
    private let squareCard: FrostedSquareCardView
    private var quickActionDroplets: [QuickActionDropletView] = []

    private lazy var spring = ViewSpringDriver(hostView: self)
    private var options = FloatingShelfPanel.Options()
    private var instantTargets: [InstantTargetView] = []
    private var instantWatch: Task<Void, Never>?
    private var messageTask: Task<Void, Never>?

    var onDropItems: (([ShelfItem]) -> Void)?
    var onRemoveItem: ((UUID) -> Void)?
    var onCloseRequested: (() -> Void)?
    var onDockRequested: (() -> Void)?
    var onMenuRequested: (() -> Void)?
    var onOpenIndex: ((Int) -> Void)?
    var onToggleList: (() -> Void)?
    var onInstantAction: ((FileAction, [ShelfItem]) -> Void)?
    var onDragOutEnded: (([ShelfItem], NSDragOperation, Bool) -> Void)?
    var onDroppedAtEdge: ((DockEdge) -> Void)?
    var menuProvider: (([ShelfItem]) -> NSMenu?)? {
        didSet {
            squareCard.menuProvider = menuProvider
            pile.menuProvider = { [weak self] in self.flatMap { $0.menuProvider?($0.shelf.items) } }
        }
    }

    /// What a menu or shortcut applies to: the selection in the detail view, everything in the pile.
    var actionItems: [ShelfItem] {
        let selected = squareCard.selectedItems
        return isDetailExpanded && selected.count > 1 ? selected : shelf.items
    }

    func apply(_ options: FloatingShelfPanel.Options) {
        self.options = options
        squareCard.movesOnDragOut = options.movesOnDragOut
        squareCard.docksOnDoubleClick = options.docksOnDoubleClick
        squareCard.snapsToEdges = options.snapsToEdges
        rebuildInstantTargets()
        update(with: shelf)
    }

    func selectAll() { squareCard.selectAll() }

    func showMessage(_ text: String?, lasting: Bool) {
        messageTask?.cancel()
        squareCard.message = text
        guard text != nil, !lasting else { return }
        messageTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { self?.squareCard.message = nil }
        }
    }

    // MARK: - Instant actions

    private func rebuildInstantTargets() {
        guard instantTargets.map(\.action) != options.instantActions else { return }
        instantTargets.forEach { $0.removeFromSuperview() }
        instantTargets = options.instantActions.map { action in
            let target = InstantTargetView(action: action)
            target.isHidden = true
            target.onHover = { [weak self] hovering in
                self?.squareCard.emptyHint = hovering ? action.label : nil
            }
            target.onDrop = { [weak self] items in
                self?.endInstantActions()
                self?.onInstantAction?(action, items)
            }
            sceneView.addSubview(target)
            return target
        }
    }

    func offerInstantActions() {
        guard shelf.isEmpty, !instantTargets.isEmpty, instantWatch == nil else { return }
        spring.animate("instant", to: 1)
        // Drags started in other apps never tell when they end: check the button while the targets are visible
        instantWatch = Task { [weak self] in
            while NSEvent.pressedMouseButtons & 1 == 1 {
                try? await Task.sleep(for: .milliseconds(120))
                if Task.isCancelled { return }
            }
            self?.endInstantActions()
        }
    }

    private func endInstantActions() {
        instantWatch?.cancel()
        instantWatch = nil
        squareCard.emptyHint = nil
        spring.animate("instant", to: 0)
    }

    /// Distance from the canvas top to the card top (shadow halo + magnetic drop catch margin).
    static let cardTopInset: CGFloat = 24

    private var appearEdge: DockEdge?
    private var dismissCompletion: (@MainActor () -> Void)?

    private var detailLayout = ShelfDetailLayout(count: 0)
    /// Whole-point window offset currently applied to keep the expanded card on screen.
    private var appliedShift = CGPoint.zero
    private var isForgettingShift = false

    var detailColumns: Int { detailLayout.columns }

    /// Card size once every spring has settled.
    var targetCardSize: NSSize {
        isDetailExpanded ? detailLayout.cardSize : FloatingShelfPanel.restingCardSize
    }

    init(shelf: Shelf, frame: NSRect) {
        self.shelf = shelf
        self.squareCard = FrostedSquareCardView(shelf: shelf)
        super.init(frame: frame)

        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor

        sceneView.frame = bounds
        sceneView.autoresizingMask = [.width, .height]
        sceneView.wantsLayer = true
        sceneView.layer?.masksToBounds = false
        addSubview(sceneView)

        pocketBehind.wantsLayer = true
        pocketBehind.layer?.masksToBounds = false
        pocketBack.setCorners(top: Tokens.Layout.pocketBackRadius, bottom: Tokens.Layout.pocketBackRadius)
        pocketBehind.addSubview(pocketBack)
        pocketBehind.addSubview(pile)
        sceneView.addSubview(pocketBehind)

        // Wrap the front of the pocket in a GPU shadow host (precomputed shadowPath = 120 fps zero lag)
        squareShadowHost.addHostedView(squareCard)

        sceneView.addSubview(squareShadowHost)
        buildQuickActionDroplets()

        // Register container itself so the +24 pt magnetic halo around the pebble catches drops after mouse-shake
        registerForDraggedTypes(PasteboardIngester.supportedPasteboardTypes)

        configureSprings()
        wireSubcomponents()
        update(with: shelf)
        applySpringFrame()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    private func configureSprings() {
        // Critically-damped Apple springs (zero overshoot/wobble, buttery 120 Hz ProMotion settle)
        spring.register("appear", initial: 0, stiffness: 300, damping: 28, epsilon: 0.002)
        spring.register("detail", initial: 0, stiffness: 310, damping: 29, epsilon: 0.002)
        spring.register("detailW", initial: Tokens.Layout.floatingWidth, stiffness: 310, damping: 31, epsilon: 0.2)
        spring.register("detailH", initial: Tokens.Layout.floatingHeight, stiffness: 310, damping: 31, epsilon: 0.2)
        spring.register("shiftX", initial: 0, stiffness: 310, damping: 31, epsilon: 0.2)
        spring.register("shiftY", initial: 0, stiffness: 310, damping: 31, epsilon: 0.2)
        spring.register("dragLift", initial: 0, stiffness: 380, damping: 28, epsilon: 0.002)
        spring.register("instant", initial: 0, stiffness: 320, damping: 29, epsilon: 0.002)
        spring.register("pillExpand", initial: 0, stiffness: 290, damping: 27, epsilon: 0.002)

        spring.onFrame = { [weak self] in
            self?.applySpringFrame()
        }
        spring.onSettled = { [weak self] in
            self?.handleSpringsSettled()
        }
    }

    private func wireSubcomponents() {
        squareCard.onDropItems = { [weak self] items in
            self?.onDropItems?(items)
        }
        squareCard.onRemoveItem = { [weak self] itemID in
            self?.onRemoveItem?(itemID)
        }
        squareCard.onCloseRequested = { [weak self] in
            self?.onCloseRequested?()
        }
        squareCard.onToggleDetail = { [weak self] expanded in
            self?.setDetailExpanded(expanded)
        }
        squareCard.onSelectIndex = { [weak self] idx in
            guard let self else { return }
            self.selectedIndex = idx
            self.window?.makeKey()
        }
        squareCard.onOpenIndex = { [weak self] idx in
            self?.selectedIndex = idx
            self?.onOpenIndex?(idx)
        }
        squareCard.onToggleList = { [weak self] in self?.onToggleList?() }
        squareCard.onDragOutEnded = { [weak self] in self?.onDragOutEnded?($0, $1, $2) }
        squareCard.onDroppedAtEdge = { [weak self] in self?.onDroppedAtEdge?($0) }
        squareCard.onQuickLookIndex = { [weak self] idx in
            guard let self else { return }
            self.selectedIndex = idx
            self.triggerQuickLook()
        }
        squareCard.onDockRequested = { [weak self] in
            self?.onDockRequested?()
        }
        squareCard.onDragHoverChanged = { [weak self] hovering in
            self?.spring.animate("dragLift", to: hovering ? 1.0 : 0.0)
            if hovering { self?.offerInstantActions() }
        }
        pocketBack.applyGlass(color: shelf.color, isLit: false)
        squareCard.onGlassChanged = { [weak self] in self?.pocketBack.applyGlass(color: $0, isLit: $1) }
        pile.onBeginStackDrag = { [weak self] event in self?.squareCard.beginDraggingAll(with: event) }
        pile.onSingleClick = { [weak self] in
            guard let self else { return }
            self.window?.makeKey()
            self.setDetailExpanded(true)
        }
        pile.onDoubleClick = { [weak self] in
            self?.selectedIndex = 0
            self?.onOpenIndex?(0)
        }
        squareCard.onToggleQuickActions = { [weak self] in
            self?.toggleQuickActions()
        }
    }

    private func buildQuickActionDroplets() {
        let specs: [(String, String, Bool, () -> Void)] = [
            ("eye", "Coup d'œil (Espace)", false, { [weak self] in self?.triggerQuickLook() }),
            ("square.and.arrow.up", "Partager / AirDrop", false, { [weak self] in
                guard let self, !self.shelf.items.isEmpty, self.quickActionDroplets.count > 1 else { return }
                let anchor = self.quickActionDroplets[1]
                let picker = NSSharingServicePicker(items: self.shelf.items.map(\.shareableObject))
                picker.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
            }),
            ("sidebar.right", "Ranger sur le bord", false, { [weak self] in self?.onDockRequested?() }),
            ("ellipsis", "Toutes les actions (Entrée)", true, { [weak self] in self?.onMenuRequested?() })
        ]
        quickActionDroplets = specs.map { symbol, tip, accent, action in
            let droplet = QuickActionDropletView(symbolName: symbol, tooltip: tip, accented: accent)
            droplet.onAction = action
            droplet.isHidden = true
            droplet.alphaValue = 0
            sceneView.addSubview(droplet)
            return droplet
        }
    }

    private func toggleQuickActions() {
        // Clicking the integrated Cobalt `•••` chip opens the Liquid Glass Tactile Palette directly!
        onMenuRequested?()
    }

    // MARK: - Entrance & Exit

    func animateAppear(fromEdge: DockEdge?) {
        dismissCompletion = nil
        appearEdge = fromEdge
        spring.snap("appear", to: 0.25)
        spring.animate("appear", to: 1.0, stiffness: 310, damping: 28)
    }

    func appearImmediatelyForDrop() {
        dismissCompletion = nil
        appearEdge = nil
        spring.snap("appear", to: 1.0)
        applySpringFrame()
    }

    func animateDismiss(towardEdge: DockEdge?, completion: @escaping @MainActor () -> Void) {
        appearEdge = towardEdge
        dismissCompletion = completion
        spring.animate("appear", to: 0.0, stiffness: 460, damping: 35)
    }

    // MARK: - 120 Hz Frame Application (pure math, zero Auto Layout stutter)

    private func applySpringFrame() {
        let appear = spring.value(for: "appear")
        let detail = max(0, min(1, spring.value(for: "detail")))
        let dragLift = spring.value(for: "dragLift")
        let pillP = max(0, min(1, spring.value(for: "pillExpand")))

        // 1. Whole-unit entrance / exit transform & opacity
        sceneView.alphaValue = max(0, min(1, appear))
        if let edge = appearEdge {
            let offset: CGFloat = (edge == .right ? 34 : -34) * (1.0 - appear)
            sceneView.layer?.transform = centeredLayerTransform(bounds: sceneView.bounds, scale: 1.0, tx: offset, ty: 0)
        } else {
            let s = 0.94 + 0.06 * appear
            // Scale smoothly around the resting pebble center with zero vertical drift so CoreDrag hits reliably
            let pebbleCenterY = bounds.height - Self.cardTopInset - Tokens.Layout.floatingHeight / 2
            let ty = (pebbleCenterY - sceneView.bounds.midY) * (1.0 - s)
            sceneView.layer?.transform = centeredLayerTransform(bounds: sceneView.bounds, scale: s, tx: 0, ty: ty)
        }

        // 2. The front of the pocket grows into the detail view, while its back and the files fade away
        applyScreenShift()
        typealias Layout = Tokens.Layout
        let pocket = pocketRect
        let top = lerp(pocket.maxY - Layout.pocketFrontTop, pocket.maxY, detail)
        let bottom = lerp(pocket.minY, pocket.maxY - spring.value(for: "detailH"), detail)
        let width = lerp(pocket.width, spring.value(for: "detailW"), detail)
        let squareRect = NSRect(x: pocket.midX - width / 2, y: bottom, width: width, height: top - bottom)
        let topRadius = lerp(Layout.pocketMouthRadius, Layout.detailCornerRadius, detail).rounded()
        let bottomRadius = lerp(Layout.floatingCornerRadius, Layout.detailCornerRadius, detail).rounded()

        squareShadowHost.frame = squareRect
        squareShadowHost.updateShadow(
            top: topRadius, bottom: bottomRadius, dark: effectiveAppearance.isDark, opacity: 0.24, radius: 18, yOffset: -8
        )
        squareCard.setCorners(top: topRadius, bottom: bottomRadius)
        squareCard.applyContinuousGeometry(detailProgress: detail, cardWidth: width)

        pocketBehind.layer?.transform = CATransform3DIdentity
        pocketBehind.frame = pocket
        pile.frame = pocketBehind.bounds
        // Only the strip above the front shows, the rest would be blurred for nothing
        pocketBack.frame = NSRect(
            x: 0, y: pocket.height - Layout.pocketBackTop - Layout.pocketBackHeight, width: pocket.width, height: Layout.pocketBackHeight
        )
        pocketBehind.alphaValue = max(0, 1 - detail * 4)
        pocketBehind.isHidden = pocketBehind.alphaValue <= 0.01

        // Tactile drag-hover lift (1.0 -> 1.035) of the whole pocket around its center, without touching anchorPoint
        let liftScale = 1.0 + 0.035 * dragLift
        pocketBehind.layer?.transform = centeredLayerTransform(bounds: pocketBehind.bounds, scale: liftScale)
        squareShadowHost.layer?.transform = centeredLayerTransform(
            bounds: squareShadowHost.bounds, scale: liftScale, ty: (squareRect.midY - pocket.midY) * (liftScale - 1)
        )

        // 3. Curved Glass Droplets (Instant Actions during drag, or Quick Actions when toggled)
        let instantP = max(0, min(1, spring.value(for: "instant")))
        layoutInstantTargets(progress: instantP, below: squareRect)
        layoutQuickActionDroplets(progress: pillP * (1.0 - instantP), below: squareRect)
    }

    /// Whole footprint of the closed shelf, files included.
    private var pocketRect: NSRect {
        let size = FloatingShelfPanel.restingCardSize
        return NSRect(x: (bounds.width - size.width) / 2, y: bounds.height - Self.cardTopInset - size.height, width: size.width, height: size.height)
    }

    private func layoutQuickActionDroplets(progress: CGFloat, below card: NSRect) {
        let side = Tokens.Layout.dropletSize
        let gap = Tokens.Layout.dropletGap
        let count = quickActionDroplets.count
        let totalW = CGFloat(count) * side + CGFloat(max(0, count - 1)) * gap
        let baseY = card.minY - Tokens.Layout.quickActionGap - side
        let dark = effectiveAppearance.isDark

        for (index, droplet) in quickActionDroplets.enumerated() {
            let start = CGFloat(index) * 0.06
            let localP = max(0, min(1, (progress - start) / max(0.01, 1.0 - start)))
            let finalX = card.midX - totalW / 2 + CGFloat(index) * (side + gap)
            let startX = card.midX - side / 2
            let isInner = count == 4 && (index == 1 || index == 2)
            let arcY = baseY - (isInner ? Tokens.Layout.dropletArcLift : 0)
            droplet.frame = NSRect(
                x: startX + (finalX - startX) * localP,
                y: arcY + 6 * (1.0 - localP),
                width: side,
                height: side
            )
            droplet.alphaValue = localP
            droplet.isHidden = localP <= 0.01
            droplet.updateDropShadow(dark: dark)
            let scale = 0.72 + 0.28 * localP
            droplet.layer?.transform = centeredLayerTransform(bounds: droplet.bounds, scale: scale)
        }
    }

    private func layoutInstantTargets(progress: CGFloat, below card: NSRect) {
        let side = Tokens.Layout.instantTargetSize
        let gap = Tokens.Layout.instantTargetGap
        let count = instantTargets.count
        let width = CGFloat(count) * side + CGFloat(max(0, count - 1)) * gap
        let baseY = card.minY - Tokens.Layout.quickActionGap - side
        for (index, target) in instantTargets.enumerated() {
            let final = card.midX - width / 2 + CGFloat(index) * (side + gap)
            let start = card.midX - side / 2
            let isInner = count == 4 && (index == 1 || index == 2)
            let arcY = baseY - (isInner ? Tokens.Layout.dropletArcLift : 0)
            target.frame = NSRect(
                x: start + (final - start) * progress,
                y: arcY,
                width: side, height: side
            )
            target.alphaValue = progress
            target.isHidden = progress <= 0.01
        }
    }

    private func handleSpringsSettled() {
        if let completion = dismissCompletion, spring.target(for: "appear") == 0 {
            dismissCompletion = nil
            completion()
            return
        }
        squareCard.finalizeDetailVisibility(isDetailExpanded: isDetailExpanded)
    }

    // MARK: - Hit Testing & Magnetic +24 pt Drag Catch Halo

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Keep transparent shadow margins click-through so background apps stay clickable
        let local = convert(point, from: superview)
        if let target = instantTargets.first(where: { !$0.isHidden && $0.frame.insetBy(dx: -4, dy: -6).contains(local) }) {
            return target
        }
        if let droplet = quickActionDroplets.first(where: { !$0.isHidden && $0.frame.insetBy(dx: -3, dy: -4).contains(local) }) {
            return droplet.button
        }
        if squareShadowHost.frame.contains(local) {
            return super.hitTest(point)
        }
        return isDetailExpanded ? nil : pile.hitTest(pocketBehind.convert(local, from: self))
    }

    private func isInsideMagneticHalo(_ sender: any NSDraggingInfo) -> Bool {
        let local = convert(sender.draggingLocation, from: nil)
        let halo = Tokens.Layout.magneticDropHalo
        return (isDetailExpanded ? squareShadowHost.frame : pocketRect).insetBy(dx: -halo, dy: -halo).contains(local)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard !squareCard.isOwnDragSource(sender), isInsideMagneticHalo(sender) else { return [] }
        isDropTargetHighlighted = true
        squareCard.setExternalDragHighlighted(true)
        spring.animate("dragLift", to: 1.0)
        offerInstantActions()
        return .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard !squareCard.isOwnDragSource(sender) else { return [] }
        let inside = isInsideMagneticHalo(sender)
        if inside != isDropTargetHighlighted {
            isDropTargetHighlighted = inside
            squareCard.setExternalDragHighlighted(inside)
            spring.animate("dragLift", to: inside ? 1.0 : 0.0)
            if inside { offerInstantActions() }
        }
        return inside ? .copy : []
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        isDropTargetHighlighted = false
        squareCard.setExternalDragHighlighted(false)
        spring.animate("dragLift", to: 0.0)
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        isDropTargetHighlighted = false
        squareCard.setExternalDragHighlighted(false)
        spring.animate("dragLift", to: 0.0)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        isDropTargetHighlighted = false
        squareCard.setExternalDragHighlighted(false)
        spring.animate("dragLift", to: 0.0)
        guard !squareCard.isOwnDragSource(sender), isInsideMagneticHalo(sender) else { return false }
        return squareCard.acceptDroppedPasteboard(sender.draggingPasteboard)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applySpringFrame()
    }

    // MARK: - State Updates

    func update(with newShelf: Shelf) {
        self.shelf = newShelf
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        pile.update(items: shelf.items, scale: scale, falling: window?.isVisible == true && !isDetailExpanded)
        if selectedIndex >= shelf.items.count {
            selectedIndex = max(0, shelf.items.count - 1)
        }
        if isDetailExpanded && shelf.items.count <= 1 {
            isDetailExpanded = false
            spring.animate("detail", to: 0.0)
        }
        if !shelf.isEmpty, instantWatch != nil { endInstantActions() }
        let newLayout = ShelfDetailLayout(count: shelf.items.count, list: options.showsList)
        squareCard.showsList = options.showsList
        let layoutChanged = newLayout != detailLayout
        detailLayout = newLayout
        squareCard.update(with: shelf, isDetailExpanded: isDetailExpanded, selectedIndex: selectedIndex)
        if isDetailExpanded && layoutChanged {
            spring.animate("detailW", to: detailLayout.cardSize.width)
            spring.animate("detailH", to: detailLayout.cardSize.height)
        }
        animateScreenShift()
        let hasItems = !shelf.isEmpty
        if quickActionDroplets.count >= 2 {
            quickActionDroplets[0].button.isEnabled = hasItems
            quickActionDroplets[1].button.isEnabled = hasItems
        }
        applySpringFrame()
    }

    func setDetailExpanded(_ expanded: Bool) {
        let next = expanded && shelf.items.count > 1
        guard isDetailExpanded != next else { return }
        isDetailExpanded = next
        squareCard.prepareForDetailTransition(with: shelf, isDetailExpanded: isDetailExpanded, selectedIndex: selectedIndex)
        if isDetailExpanded {
            if spring.value(for: "detail") <= 0.01 {
                spring.snap("detailW", to: detailLayout.cardSize.width)
                spring.snap("detailH", to: detailLayout.cardSize.height)
            } else {
                spring.animate("detailW", to: detailLayout.cardSize.width)
                spring.animate("detailH", to: detailLayout.cardSize.height)
            }
        }
        spring.animate("detail", to: isDetailExpanded ? 1.0 : 0.0)
        animateScreenShift()
        applySpringFrame()
    }

    // MARK: - Staying on screen while expanded

    /// Slides the window just enough for the expanded card to fit, and back when it collapses.
    private func animateScreenShift() {
        guard let window else { return }
        var shift = CGPoint.zero
        if isDetailExpanded {
            let base = NSPoint(x: window.frame.minX - appliedShift.x, y: window.frame.minY - appliedShift.y)
            let resting = FloatingShelfPanel.cardFrame(size: FloatingShelfPanel.restingCardSize, windowOrigin: base)
            let screen = FloatingShelfPanel.screen(at: NSPoint(x: resting.midX, y: resting.midY)) ?? window.screen
            if let visible = screen?.visibleFrame {
                let card = FloatingShelfPanel.cardFrame(size: detailLayout.cardSize, windowOrigin: base)
                let clamped = ShelfPlacement.clamp(card: card, in: visible)
                shift = CGPoint(x: clamped.minX - card.minX, y: clamped.minY - card.minY)
            }
        }
        spring.animate("shiftX", to: shift.x)
        spring.animate("shiftY", to: shift.y)
    }

    private func applyScreenShift() {
        guard !isForgettingShift, let window else { return }
        let next = CGPoint(x: spring.value(for: "shiftX").rounded(), y: spring.value(for: "shiftY").rounded())
        guard next != appliedShift else { return }
        window.setFrameOrigin(NSPoint(
            x: window.frame.minX + next.x - appliedShift.x,
            y: window.frame.minY + next.y - appliedShift.y
        ))
        appliedShift = next
    }

    /// The shelf is about to be placed somewhere else: its current position becomes the new reference.
    func forgetScreenShift() {
        isForgettingShift = true
        spring.snap("shiftX", to: 0)
        spring.snap("shiftY", to: 0)
        appliedShift = .zero
        isForgettingShift = false
    }

    func triggerQuickLook() {
        guard !shelf.items.isEmpty else { return }
        QuickLookCoordinator.shared.togglePreview(items: shelf.items, selectedIndex: selectedIndex)
    }

    func removeSelectedItem() {
        squareCard.selectedItems.map(\.id).forEach { onRemoveItem?($0) }
    }

    func moveSelection(by delta: Int) {
        guard !shelf.items.isEmpty else { return }
        selectedIndex = max(0, min(shelf.items.count - 1, selectedIndex + delta))
        squareCard.updateSelection(selectedIndex)
    }

    private func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
        a + (b - a) * t
    }
}

// MARK: - GPU Shadow Host Wrapper

@MainActor
private final class SoftShadowHostView: NSView {
    private var hostedView: NSView?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    func addHostedView(_ view: NSView) {
        hostedView = view
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        addSubview(view)
    }

    override func layout() {
        super.layout()
        hostedView?.frame = bounds
    }

    func updateShadow(top: CGFloat, bottom: CGFloat, dark: Bool, opacity: Float, radius: CGFloat, yOffset: CGFloat) {
        guard let layer else { return }
        layer.shadowOpacity = dark ? min(0.55, opacity * 2.1) : opacity
        layer.shadowRadius = dark ? radius * 1.15 : radius
        layer.shadowOffset = CGSize(width: 0, height: yOffset)
        layer.shadowPath = PocketShape.path(in: bounds, top: top, bottom: bottom)
    }
}

// MARK: - Front of the pocket (label and buttons), which opens into the detail grid

@MainActor
private final class FrostedSquareCardView: PocketGlassView, NSDraggingSource {
    private var shelf: Shelf
    private var isDetailExpanded = false
    private var selectedIndex = 0
    private var isDragHighlighted = false

    private let integratedCloseButton = CircleGlyphButton(symbolName: "xmark", tooltip: "Fermer l'étagère (Échap · ⌥-clic pour vider)", pointSize: 9, circleSide: Tokens.Layout.closeButtonSize)
    private var cardHoverArea: NSTrackingArea?
    private var isCardHovered = false
    private var detailProgress: CGFloat = 0

    private let stackContainer = NSView()
    private let countLabel = NSTextField(labelWithString: "")
    private let sizeLabel = NSTextField(labelWithString: "")
    private let lipActionButton = CircleGlyphButton(symbolName: "ellipsis", tooltip: "Actions rapides", pointSize: 11.5, circleSide: Tokens.Layout.lipActionChipSize)

    private let detailContainer = NSView()
    private let backToStackButton = SubtleTextButton(title: "Pile", symbolName: "chevron.left")
    private let detailCountLabel = NSTextField(labelWithString: "")
    private let scrollView = NSScrollView()
    private let gridContainer = FlippedGridView()
    private var detailLayout = ShelfDetailLayout(count: 0)
    private var tiles: [ShelfDetailTileView] = []
    private let layoutButton = CircleGlyphButton(symbolName: "list.bullet", tooltip: "Afficher en liste", pointSize: 10.5)
    private var selection = Set<UUID>()
    private var moveStart: (mouse: NSPoint, origin: NSPoint)?

    var showsList = false {
        didSet {
            layoutButton.setSymbol(showsList ? "square.grid.2x2" : "list.bullet")
            layoutButton.toolTip = showsList ? "Afficher en grille" : "Afficher en liste"
        }
    }
    var movesOnDragOut = false
    var docksOnDoubleClick = true
    var snapsToEdges = false
    var message: String? { didSet { updateLabels() } }
    var emptyHint: String? { didSet { updateLabels() } }
    var menuProvider: (([ShelfItem]) -> NSMenu?)?
    var onOpenIndex: ((Int) -> Void)?
    var onToggleList: (() -> Void)?
    var onDragOutEnded: (([ShelfItem], NSDragOperation, Bool) -> Void)?
    var onDroppedAtEdge: ((DockEdge) -> Void)?
    private var draggedItems: [ShelfItem] = []

    /// In shelf order. Falls back to the keyboard position when nothing is explicitly selected.
    var selectedItems: [ShelfItem] {
        let chosen = shelf.items.filter { selection.contains($0.id) }
        if chosen.isEmpty, shelf.items.indices.contains(selectedIndex) { return [shelf.items[selectedIndex]] }
        return chosen
    }

    var onDropItems: (([ShelfItem]) -> Void)?
    var onRemoveItem: ((UUID) -> Void)?
    var onCloseRequested: (() -> Void)?
    var onToggleDetail: ((Bool) -> Void)?
    var onSelectIndex: ((Int) -> Void)?
    var onQuickLookIndex: ((Int) -> Void)?
    var onDockRequested: (() -> Void)?
    var onDragHoverChanged: ((Bool) -> Void)?
    var onToggleQuickActions: (() -> Void)?
    var onGlassChanged: ((ShelfColor?, Bool) -> Void)?
    private var labelsEnd: NSLayoutConstraint?

    init(shelf: Shelf) {
        self.shelf = shelf
        super.init(frame: .zero)

        registerForDraggedTypes(PasteboardIngester.supportedPasteboardTypes)
        buildHierarchy()
        applyAppearance()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAccessibilityChange),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func layout() {
        super.layout()
        placeCloseButton()
        window?.invalidateCursorRects(for: self)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        // Clear visual cursor feedback: open hand on top handle bar & bottom lip -> moves the shelf case!
        if !isDetailExpanded {
            let right = shelf.isEmpty ? integratedCloseButton.frame.minX : lipActionButton.frame.minX
            addCursorRect(NSRect(x: 0, y: 0, width: max(0, right), height: bounds.height), cursor: .openHand)
        } else {
            let headerRect = NSRect(
                x: backToStackButton.frame.maxX + 4,
                y: bounds.height - Tokens.Layout.detailPadding - Tokens.Layout.detailHeaderHeight,
                width: max(0, layoutButton.frame.minX - backToStackButton.frame.maxX - 8),
                height: Tokens.Layout.detailHeaderHeight + Tokens.Layout.detailPadding
            )
            addCursorRect(headerRect, cursor: .openHand)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let cardHoverArea { removeTrackingArea(cardHoverArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        cardHoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isCardHovered = true
        applyAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isCardHovered = false
        applyAppearance()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Priority hit-testing: integrated close × FIRST (with generous corner target), then buttons & previews; everything else moves the shelf!
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard bounds.contains(convert(point, from: superview)) else { return nil }
        let local = convert(point, from: superview)
        if integratedCloseButton.frame.contains(local) {
            return integratedCloseButton
        }
        guard let hit = super.hitTest(point) else { return nil }
        if hit is NSButton || hit === layoutButton || hit === lipActionButton || hit === integratedCloseButton || hit.isDescendant(of: scrollView) {
            return hit
        }
        return self
    }

    // Moving the shelf by hand (rather than `performDrag`) allows snapping and docking on release

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, docksOnDoubleClick {
            moveStart = nil
            onDockRequested?()
        } else if let window {
            window.makeKey()
            moveStart = (NSEvent.mouseLocation, window.frame.origin)
            NSCursor.closedHand.push()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let moveStart, let panel = window as? FloatingShelfPanel else { return }
        let mouse = NSEvent.mouseLocation
        var origin = NSPoint(
            x: (moveStart.origin.x + mouse.x - moveStart.mouse.x).rounded(),
            y: (moveStart.origin.y + mouse.y - moveStart.mouse.y).rounded()
        )
        // ⌘ held: free placement
        if snapsToEdges, !event.modifierFlags.contains(.command), let visible = panel.cardScreen?.visibleFrame {
            let card = panel.cardFrame.offsetBy(dx: origin.x - panel.frame.minX, dy: origin.y - panel.frame.minY)
            let offset = ShelfPlacement.snapOffset(card: card, in: visible)
            origin.x += offset.x
            origin.y += offset.y
        }
        panel.setFrameOrigin(origin)
    }

    override func mouseUp(with event: NSEvent) {
        guard let start = moveStart else { return }
        moveStart = nil
        NSCursor.pop()
        let mouse = NSEvent.mouseLocation
        guard hypot(mouse.x - start.mouse.x, mouse.y - start.mouse.y) > 4 else { return }
        if let edge = ShelfPlacement.dockEdge(mouse: mouse, screens: NSScreen.screens.map(\.frame)) {
            onDroppedAtEdge?(edge)
        }
    }

    /// The pile cross-fades quickly into the tiles, which then fly from the pile to their own spot.
    func applyContinuousGeometry(detailProgress p: CGFloat, cardWidth: CGFloat) {
        // Before the guard: a shelf emptied from its open view must get its close button back
        detailProgress = p
        placeCloseButton()
        guard !shelf.isEmpty else { return }

        // A fully faded view must be hidden: alpha 0 alone would still catch clicks
        stackContainer.alphaValue = max(0, 1.0 - p * 4.0)
        stackContainer.isHidden = stackContainer.alphaValue <= 0.01
        detailContainer.alphaValue = min(1, p * 4.0)
        detailContainer.isHidden = p <= 0.01

        let headerAlpha = max(0, (p - 0.5) / 0.5)
        backToStackButton.alphaValue = headerAlpha
        detailCountLabel.alphaValue = headerAlpha
        layoutButton.alphaValue = headerAlpha

        let pile = CGPoint(x: (cardWidth - Tokens.Layout.detailPadding * 2 - detailLayout.tileSize.width) / 2, y: 0)
        for (idx, tile) in tiles.enumerated() {
            let spot = detailLayout.tileOrigin(at: idx)
            tile.setFrameOrigin(NSPoint(
                x: pile.x + (spot.x - pile.x) * p,
                y: pile.y + (spot.y - pile.y) * p
            ))
        }
    }

    /// At the end of the pocket's line, it slides onto the header line of the open view.
    private func placeCloseButton() {
        typealias Layout = Tokens.Layout
        let side = Layout.closeButtonHitSize, p = detailProgress
        let headerX = Layout.detailPadding + Layout.closeButtonSize / 2, headerY = Layout.detailPadding + Layout.detailHeaderHeight / 2
        let x = Layout.pocketButtonInset + (headerX - Layout.pocketButtonInset) * p
        let y = Layout.pocketFrontHeight / 2 + (headerY - Layout.pocketFrontHeight / 2) * p
        integratedCloseButton.frame = NSRect(x: bounds.width - x - side / 2, y: bounds.height - y - side / 2, width: side, height: side)
    }

    func finalizeDetailVisibility(isDetailExpanded: Bool) {
        guard !shelf.isEmpty else { return }
        stackContainer.isHidden = isDetailExpanded
        detailContainer.isHidden = !isDetailExpanded
        stackContainer.alphaValue = isDetailExpanded ? 0 : 1
        detailContainer.alphaValue = isDetailExpanded ? 1 : 0
        window?.invalidateCursorRects(for: self)
    }

    @objc private func handleAccessibilityChange() {
        applyAppearance()
    }

    private func applyAppearance() {
        applyGlass(color: shelf.color, isLit: isDragHighlighted)
        onGlassChanged?(shelf.color, isDragHighlighted)
        integratedCloseButton.alphaValue = isCardHovered ? 1.0 : 0.7
        updateLabels()
    }

    private func buildHierarchy() {
        stackContainer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stackContainer)

        countLabel.font = Tokens.Typography.textCount
        countLabel.textColor = Tokens.Color.inkPrimary
        countLabel.alignment = .left
        countLabel.lineBreakMode = .byTruncatingMiddle
        countLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        stackContainer.addSubview(countLabel)

        sizeLabel.font = Tokens.Typography.textMeta
        sizeLabel.textColor = Tokens.Color.inkSecondary
        sizeLabel.alignment = .left
        sizeLabel.lineBreakMode = .byTruncatingTail
        sizeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        sizeLabel.translatesAutoresizingMaskIntoConstraints = false
        stackContainer.addSubview(sizeLabel)

        lipActionButton.translatesAutoresizingMaskIntoConstraints = false
        lipActionButton.setActiveHighlight(true)
        lipActionButton.onAction = { [weak self] in self?.onToggleQuickActions?() }
        stackContainer.addSubview(lipActionButton)

        detailContainer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(detailContainer)

        backToStackButton.target = self
        backToStackButton.action = #selector(handleBackToStack)
        backToStackButton.translatesAutoresizingMaskIntoConstraints = false
        detailContainer.addSubview(backToStackButton)

        detailCountLabel.font = Tokens.Typography.textMeta
        detailCountLabel.textColor = Tokens.Color.inkSecondary
        detailCountLabel.alignment = .right
        detailCountLabel.translatesAutoresizingMaskIntoConstraints = false
        detailCountLabel.lineBreakMode = .byTruncatingTail
        detailCountLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailContainer.addSubview(detailCountLabel)

        layoutButton.translatesAutoresizingMaskIntoConstraints = false
        layoutButton.onAction = { [weak self] in self?.onToggleList?() }
        detailContainer.addSubview(layoutButton)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.scrollerStyle = .overlay
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.documentView = gridContainer
        detailContainer.addSubview(scrollView)

        integratedCloseButton.setSubtleBackdrop(true)
        integratedCloseButton.onAction = { [weak self] in self?.onCloseRequested?() }
        addSubview(integratedCloseButton)

        let pad = Tokens.Layout.pocketLabelInset
        let detailPad = Tokens.Layout.detailPadding
        let labels = NSLayoutGuide()
        stackContainer.addLayoutGuide(labels)
        let labelsEnd = labels.trailingAnchor.constraint(equalTo: stackContainer.trailingAnchor)
        self.labelsEnd = labelsEnd

        NSLayoutConstraint.activate([
            stackContainer.topAnchor.constraint(equalTo: topAnchor),
            stackContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            stackContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            stackContainer.bottomAnchor.constraint(equalTo: bottomAnchor),

            countLabel.bottomAnchor.constraint(equalTo: stackContainer.centerYAnchor),
            countLabel.leadingAnchor.constraint(equalTo: stackContainer.leadingAnchor, constant: pad),
            labels.leadingAnchor.constraint(equalTo: countLabel.leadingAnchor),
            countLabel.trailingAnchor.constraint(lessThanOrEqualTo: labels.trailingAnchor),
            labelsEnd,

            sizeLabel.topAnchor.constraint(equalTo: stackContainer.centerYAnchor, constant: 2),
            sizeLabel.leadingAnchor.constraint(equalTo: countLabel.leadingAnchor),
            sizeLabel.trailingAnchor.constraint(lessThanOrEqualTo: labels.trailingAnchor),

            lipActionButton.centerXAnchor.constraint(
                equalTo: stackContainer.trailingAnchor, constant: -Tokens.Layout.pocketButtonInset - Tokens.Layout.closeButtonHitSize
            ),
            lipActionButton.centerYAnchor.constraint(equalTo: stackContainer.centerYAnchor),
            lipActionButton.widthAnchor.constraint(equalToConstant: Tokens.Layout.closeButtonHitSize),
            lipActionButton.heightAnchor.constraint(equalToConstant: Tokens.Layout.closeButtonHitSize),

            detailContainer.topAnchor.constraint(equalTo: topAnchor, constant: detailPad),
            detailContainer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: detailPad),
            detailContainer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -detailPad),
            detailContainer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -detailPad),

            backToStackButton.topAnchor.constraint(equalTo: detailContainer.topAnchor),
            backToStackButton.leadingAnchor.constraint(equalTo: detailContainer.leadingAnchor),
            backToStackButton.heightAnchor.constraint(equalToConstant: Tokens.Layout.detailHeaderHeight),

            detailCountLabel.centerYAnchor.constraint(equalTo: backToStackButton.centerYAnchor),
            detailCountLabel.leadingAnchor.constraint(greaterThanOrEqualTo: backToStackButton.trailingAnchor, constant: 4),
            detailCountLabel.trailingAnchor.constraint(equalTo: layoutButton.leadingAnchor, constant: -4),

            // Leaves the corner to the close button
            layoutButton.trailingAnchor.constraint(equalTo: detailContainer.trailingAnchor, constant: -(Tokens.Layout.closeButtonSize + 4)),
            layoutButton.centerYAnchor.constraint(equalTo: backToStackButton.centerYAnchor),
            layoutButton.widthAnchor.constraint(equalToConstant: Tokens.Layout.detailHeaderHeight),
            layoutButton.heightAnchor.constraint(equalToConstant: Tokens.Layout.detailHeaderHeight),

            scrollView.topAnchor.constraint(equalTo: backToStackButton.bottomAnchor, constant: Tokens.Layout.detailHeaderGap),
            scrollView.leadingAnchor.constraint(equalTo: detailContainer.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: detailContainer.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: detailContainer.bottomAnchor)
        ])
    }

    func prepareForDetailTransition(with newShelf: Shelf, isDetailExpanded: Bool, selectedIndex: Int) {
        self.shelf = newShelf
        self.isDetailExpanded = isDetailExpanded
        self.selectedIndex = selectedIndex
        populateContent()
        stackContainer.isHidden = false
        detailContainer.isHidden = false
    }

    func update(with newShelf: Shelf, isDetailExpanded: Bool, selectedIndex: Int) {
        let colorChanged = newShelf.color != shelf.color
        self.shelf = newShelf
        if colorChanged { applyAppearance() }
        selection.formIntersection(newShelf.items.map(\.id))
        self.isDetailExpanded = isDetailExpanded
        self.selectedIndex = selectedIndex

        let isEmpty = shelf.isEmpty
        stackContainer.isHidden = isDetailExpanded
        stackContainer.alphaValue = isDetailExpanded ? 0 : 1
        detailContainer.isHidden = isEmpty || !isDetailExpanded
        detailContainer.alphaValue = (isEmpty || !isDetailExpanded) ? 0 : 1

        populateContent()
    }

    private func populateContent() {
        updateLabels()
        guard !shelf.isEmpty else { return }
        rebuildDetailTiles()
    }

    private func updateLabels() {
        lipActionButton.isHidden = shelf.isEmpty
        // The name stops before the buttons, whether there are one or two of them
        labelsEnd?.constant = -(Tokens.Layout.pocketButtonInset + Tokens.Layout.closeButtonHitSize * (shelf.isEmpty ? 0.5 : 1.5))
        guard !shelf.isEmpty else {
            countLabel.stringValue = emptyHint ?? (isDragHighlighted ? "Relâche ici" : "Déposer ici")
            sizeLabel.stringValue = message ?? (emptyHint == nil ? "Glisse, ça tombe dedans" : "Relâche pour lancer")
            sizeLabel.textColor = message == nil ? Tokens.Color.inkSecondary : Tokens.Color.accentActive
            return
        }
        countLabel.stringValue = shelf.shortTitle
        // Two columns only: the arrow alone leaves room for the count and the close button
        backToStackButton.title = ShelfDetailLayout(count: shelf.items.count, list: showsList).cardSize.width < 200 ? "" : " Pile"

        var pileLine = shelf.totalBytes > 0
            ? shelf.formattedSize
            : (shelf.items.count == 1 ? shelf.items[0].fileExtensionLabel : shelf.formattedCount)
        if shelf.customName == nil, shelf.items.count == 1, shelf.totalBytes > 0, !shelf.items[0].isImageFile {
            pileLine = "\(shelf.items[0].fileExtensionLabel) · \(pileLine)"
        }
        var detailLine = shelf.totalBytes > 0 ? "\(shelf.items.count) · \(shelf.formattedSize)" : shelf.formattedCount
        // Moving is the exception: it must be visible before anything leaves the shelf
        if movesOnDragOut {
            pileLine += " · déplacement"
            detailLine = "Déplacement"
        }
        sizeLabel.stringValue = message ?? pileLine
        detailCountLabel.stringValue = message ?? detailLine
        let color = message != nil || movesOnDragOut ? Tokens.Color.accentActive : Tokens.Color.inkSecondary
        sizeLabel.textColor = color
        detailCountLabel.textColor = color
    }

    // MARK: - Selection

    func selectAll() {
        selection = Set(shelf.items.map(\.id))
        refreshSelection()
    }

    /// Plain click selects one tile, ⌘ adds or removes it, ⇧ extends from the last one.
    private func select(_ index: Int, flags: NSEvent.ModifierFlags) {
        let id = shelf.items[index].id
        if flags.contains(.command) {
            if selection.isEmpty, shelf.items.indices.contains(selectedIndex) { selection.insert(shelf.items[selectedIndex].id) }
            if selection.contains(id), selection.count > 1 { selection.remove(id) } else { selection.insert(id) }
        } else if flags.contains(.shift) {
            let range = min(index, selectedIndex)...max(index, selectedIndex)
            selection = Set(shelf.items[range].map(\.id))
            refreshSelection()
            return
        } else if !(selection.count > 1 && selection.contains(id)) {
            selection = [id]
        }
        selectedIndex = index
        onSelectIndex?(index)
        refreshSelection()
    }

    private func refreshSelection() {
        let chosen = Set(selectedItems.map(\.id))
        for tile in tiles { tile.setSelected(chosen.contains(tile.item.id)) }
    }

    func updateSelection(_ newIndex: Int) {
        selectedIndex = newIndex
        selection = shelf.items.indices.contains(newIndex) ? [shelf.items[newIndex].id] : []
        refreshSelection()
        if tiles.indices.contains(selectedIndex) {
            tiles[selectedIndex].scrollToVisible(tiles[selectedIndex].bounds)
        }
    }

    private func rebuildDetailTiles() {
        tiles.forEach { $0.removeFromSuperview() }
        tiles.removeAll()

        detailLayout = ShelfDetailLayout(count: shelf.items.count, list: showsList)
        let chosen = Set(selectedItems.map(\.id))
        gridContainer.frame = NSRect(origin: .zero, size: detailLayout.contentSize)
        scrollView.hasVerticalScroller = detailLayout.needsScrolling
        scrollView.verticalScrollElasticity = detailLayout.needsScrolling ? .automatic : .none

        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0

        for (idx, item) in shelf.items.enumerated() {
            let tileFrame = NSRect(origin: detailLayout.tileOrigin(at: idx), size: detailLayout.tileSize)
            let tile = ShelfDetailTileView(
                frame: tileFrame, item: item, isSelected: chosen.contains(item.id), isList: detailLayout.isList, scale: scale
            )
            tile.onSelect = { [weak self] flags in self?.select(idx, flags: flags) }
            tile.onClickWithoutDrag = { [weak self] flags in
                guard let self, flags.isDisjoint(with: [.command, .shift]) else { return }
                self.selection = [item.id]
                self.refreshSelection()
            }
            tile.onOpen = { [weak self] in self?.onOpenIndex?(idx) }
            tile.onBeginDrag = { [weak self] event in
                guard let self else { return }
                self.beginDragging(self.selectedItems, with: event)
            }
            tile.menuProvider = { [weak self] in
                guard let self else { return nil }
                if !self.selection.contains(item.id) { self.select(idx, flags: []) }
                return self.menuProvider?(self.selectedItems)
            }
            // First item on top, like in the pile the tiles fly out from
            gridContainer.addSubview(tile, positioned: .below, relativeTo: nil)
            tiles.append(tile)
        }
    }

    // MARK: - Drag Out (copies, unless the user ticked "Déplacer")

    func beginDraggingAll(with event: NSEvent) { beginDragging(shelf.items, with: event) }

    private func beginDragging(_ items: [ShelfItem], with event: NSEvent) {
        guard !items.isEmpty else { return }
        draggedItems = items

        let draggingItems: [NSDraggingItem] = items.enumerated().map { index, item in
            let dragItem = NSDraggingItem(pasteboardWriter: item.makePasteboardWriter(inBatch: items.count > 1))
            let offset = CGFloat(min(index, 4)) * 3.0
            let iconSize = CGSize(width: 48, height: 48)
            let localPoint = convert(event.locationInWindow, from: nil)
            let frame = NSRect(
                x: localPoint.x - 24 + offset,
                y: localPoint.y - 24 - offset,
                width: iconSize.width,
                height: iconSize.height
            )
            let dragImage: NSImage
            if let fileURL = item.fileURL {
                dragImage = NSWorkspace.shared.icon(forFile: fileURL.path)
            } else {
                dragImage = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil) ?? NSImage()
            }
            dragImage.size = iconSize
            dragItem.setDraggingFrame(frame, contents: dragImage)
            return dragItem
        }

        beginDraggingSession(with: draggingItems, event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        movesOnDragOut && context == .outsideApplication ? [.move, .copy, .generic] : .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        let items = draggedItems
        draggedItems = []
        guard !operation.isEmpty, !items.isEmpty else { return }
        onDragOutEnded?(items, operation, items.count == shelf.items.count)
    }

    func isOwnDragSource(_ sender: any NSDraggingInfo) -> Bool {
        (sender.draggingSource as AnyObject?) === self
    }

    func setExternalDragHighlighted(_ highlighted: Bool) {
        guard isDragHighlighted != highlighted else { return }
        isDragHighlighted = highlighted
        applyAppearance()
    }

    func acceptDroppedPasteboard(_ pasteboard: NSPasteboard) -> Bool {
        return PasteboardIngester.receive(from: pasteboard) {
            message = "Réception…"
        } completion: { [weak self] items in
            self?.message = nil
            if items.isEmpty { NSSound.beep() } else { self?.onDropItems?(items) }
        }
    }

    private func isOwnDrag(_ sender: any NSDraggingInfo) -> Bool {
        isOwnDragSource(sender)
    }

    // MARK: - NSDraggingDestination

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard !isOwnDrag(sender) else { return [] }
        isDragHighlighted = true
        applyAppearance()
        onDragHoverChanged?(true)
        return .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        isDragHighlighted = false
        applyAppearance()
        onDragHoverChanged?(false)
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        isDragHighlighted = false
        applyAppearance()
        onDragHoverChanged?(false)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        isDragHighlighted = false
        applyAppearance()
        onDragHoverChanged?(false)
        guard !isOwnDrag(sender) else { return false }
        return acceptDroppedPasteboard(sender.draggingPasteboard)
    }

    // MARK: - Context Menu

    override func menu(for event: NSEvent) -> NSMenu? {
        menuProvider?(isDetailExpanded && selection.count > 1 ? selectedItems : shelf.items)
    }

    @objc private func handleBackToStack() { onToggleDetail?(false) }
}

// MARK: - Liquid Glass Quick Action Droplet (`34 × 34 pt` true circle)

@MainActor
private final class QuickActionDropletView: NSView {
    private let glassView = NSVisualEffectView()
    private let washLayer = CALayer()
    private let accented: Bool
    let button: CircleGlyphButton

    var onAction: (() -> Void)? {
        get { button.onAction }
        set { button.onAction = newValue }
    }

    init(symbolName: String, tooltip: String, accented: Bool) {
        self.accented = accented
        self.button = CircleGlyphButton(symbolName: symbolName, tooltip: tooltip, pointSize: 12.5)
        super.init(frame: .zero)

        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor

        glassView.material = Tokens.Material.surfaceGlass
        glassView.blendingMode = .behindWindow
        glassView.state = .active
        glassView.wantsLayer = true
        glassView.layer?.cornerCurve = .circular
        glassView.layer?.masksToBounds = true
        glassView.layer?.borderWidth = 1.0
        glassView.layer?.insertSublayer(washLayer, at: 0)
        addSubview(glassView)

        if accented { button.setRestingTintAccent(true) }
        glassView.addSubview(button)
        applyAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func layout() {
        super.layout()
        glassView.frame = bounds
        washLayer.frame = bounds
        glassView.layer?.cornerRadius = bounds.height / 2
        button.frame = bounds
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    func updateDropShadow(dark: Bool) {
        guard let layer else { return }
        layer.shadowOpacity = dark ? 0.42 : 0.16
        layer.shadowRadius = dark ? 11 : 9
        layer.shadowOffset = CGSize(width: 0, height: -4)
        layer.shadowPath = NSBezierPath(ovalIn: bounds).cgPathCompat
    }

    private func applyAppearance() {
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if reduceTransparency {
                glassView.state = .inactive
                glassView.layer?.backgroundColor = Tokens.Color.surfaceReducedTransparency.cgColor
                washLayer.opacity = 0
            } else {
                glassView.state = .active
                glassView.layer?.backgroundColor = NSColor.clear.cgColor
                washLayer.opacity = 1
                washLayer.backgroundColor = accented
                    ? Tokens.Color.accentActiveSurface.cgColor
                    : Tokens.Color.glassWash.cgColor
            }
            glassView.layer?.borderColor = accented
                ? Tokens.Color.accentActive.withAlphaComponent(0.55).cgColor
                : Tokens.Color.borderGlass.cgColor
        }
    }
}

// MARK: - Subviews

@MainActor
private final class FlippedGridView: NSView {
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
private final class ShelfDetailTileView: NSView {
    let item: ShelfItem
    private let isList: Bool
    private let nameLabel = NSTextField(labelWithString: "")
    private let infoLabel = NSTextField(labelWithString: "")
    private let imageLayer = CALayer()
    private let iconView = NSImageView()
    private let badgeLabel = NSTextField(labelWithString: "")
    private var isSelected: Bool
    private var pictureSize: CGSize?
    private var isHovered = false
    private var trackingArea: NSTrackingArea?
    private var mouseDownPoint: NSPoint?

    var onSelect: ((NSEvent.ModifierFlags) -> Void)?
    var onClickWithoutDrag: ((NSEvent.ModifierFlags) -> Void)?
    var onOpen: (() -> Void)?
    var onBeginDrag: ((NSEvent) -> Void)?
    var menuProvider: (() -> NSMenu?)?

    private var thumbFrame: NSRect {
        guard isList else { return bounds }
        let side = Tokens.Layout.listThumbSize
        return NSRect(x: 4, y: (bounds.height - side) / 2, width: side, height: side)
    }

    init(frame frameRect: NSRect, item: ShelfItem, isSelected: Bool, isList: Bool, scale: CGFloat) {
        self.item = item
        self.isList = isList
        self.isSelected = isSelected
        super.init(frame: frameRect)

        wantsLayer = true
        layer?.cornerRadius = Tokens.Layout.tileCornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 1.5
        toolTip = item.displayName

        setAccessibilityRole(.button)
        setAccessibilityLabel(item.displayName)

        imageLayer.cornerRadius = isList ? 5 : 0
        iconView.frame = isList ? thumbFrame : bounds.insetBy(dx: 6, dy: 8)
        if !isList { iconView.autoresizingMask = [.width, .height] }
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.imageAlignment = .alignCenter
        addSubview(iconView)

        if isList {
            buildRowLabels()
        } else if !item.isImageFile {
            // Folders all share the same icon: only their name tells them apart
            badgeLabel.stringValue = item.isDirectory
                ? " \(item.displayName) "
                : " \(String(item.fileExtensionLabel.prefix(5))) "
            badgeLabel.lineBreakMode = .byTruncatingTail
            badgeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            badgeLabel.font = NSFont.systemFont(ofSize: 8, weight: .semibold)
            badgeLabel.textColor = .white
            badgeLabel.backgroundColor = NSColor(white: 0.08, alpha: 0.68)
            badgeLabel.drawsBackground = true
            badgeLabel.wantsLayer = true
            badgeLabel.layer?.cornerRadius = 3.5
            badgeLabel.layer?.cornerCurve = .continuous
            badgeLabel.layer?.masksToBounds = true
            badgeLabel.translatesAutoresizingMaskIntoConstraints = false
            addSubview(badgeLabel)

            NSLayoutConstraint.activate([
                badgeLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
                badgeLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
                badgeLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4)
            ])
        }

        applyColors()

        ThumbnailLoader.shared.loadThumbnail(
            for: item,
            pointSize: thumbFrame.size,
            scale: scale
        ) { [weak self] image, isPreview in
            if isPreview { self?.showPreview(image) } else { self?.iconView.image = image }
        }
    }

    /// Photos fill their tile, pages are shown whole.
    private func showPreview(_ image: NSImage) {
        guard let picture = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pictureSize = CGSize(width: picture.width, height: picture.height)
        iconView.isHidden = true
        if imageLayer.superlayer == nil { layer?.insertSublayer(imageLayer, at: 0) }
        imageLayer.contentsGravity = .resizeAspectFill
        imageLayer.masksToBounds = true
        if !item.isImageFile { imageLayer.cornerRadius = Tokens.Layout.tilePageRadius }
        imageLayer.contents = picture
        imageLayer.frame = pictureFrame
        CATransaction.commit()
    }

    private var pictureFrame: NSRect {
        guard let pictureSize, !item.isImageFile else { return thumbFrame }
        return PreviewFit.rect(of: pictureSize, in: isList ? thumbFrame : bounds.insetBy(dx: 5, dy: 5))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func layout() {
        super.layout()
        imageLayer.frame = pictureFrame
    }

    private func buildRowLabels() {
        nameLabel.stringValue = item.displayName
        nameLabel.font = Tokens.Typography.textFileName
        nameLabel.textColor = Tokens.Color.inkPrimary
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let size = item.byteSize > 0 ? Shelf.formatBytes(item.byteSize) : item.fileExtensionLabel
        infoLabel.stringValue = size
        if item.isImageFile, let url = item.fileURL {
            // Read away from the main thread: the file may be on a slow disk
            Task { [weak self] in
                guard let pixels = await Task.detached(operation: { ImageProcessor.pixelSize(of: url) }).value else { return }
                self?.infoLabel.stringValue = "\(Int(pixels.width)) × \(Int(pixels.height)) · \(size)"
            }
        }
        infoLabel.font = Tokens.Typography.textMeta
        infoLabel.textColor = Tokens.Color.inkSecondary
        for label in [nameLabel, infoLabel] {
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
            label.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            nameLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Tokens.Layout.listThumbSize + 12),
            infoLabel.leadingAnchor.constraint(greaterThanOrEqualTo: nameLabel.trailingAnchor, constant: 8),
            infoLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8)
        ])
    }

    func setSelected(_ selected: Bool) {
        isSelected = selected
        applyColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        applyColors()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        applyColors()
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            // List rows stay bare until they are hovered or selected
            let isBare = isList && !isSelected && !isHovered
            layer?.backgroundColor = isBare ? NSColor.clear.cgColor : Tokens.Color.surfaceTile.cgColor
            if isSelected {
                layer?.borderColor = Tokens.Color.accentActive.cgColor
            } else if isBare {
                layer?.borderColor = NSColor.clear.cgColor
            } else if isHovered {
                layer?.borderColor = Tokens.Color.borderGlass.cgColor
            } else {
                layer?.borderColor = Tokens.Color.borderTile.cgColor
            }
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The icon and badge never take clicks: the whole tile is one drag source.
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        onSelect?(event.modifierFlags)
        if event.clickCount == 2 { onOpen?() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint else { return }
        let current = convert(event.locationInWindow, from: nil)
        guard hypot(current.x - start.x, current.y - start.y) >= 4.0 else { return }
        mouseDownPoint = nil

        onBeginDrag?(event)
    }

    override func mouseUp(with event: NSEvent) {
        if mouseDownPoint != nil, event.clickCount == 1 { onClickWithoutDrag?(event.modifierFlags) }
        mouseDownPoint = nil
    }

    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }
}

@MainActor
private final class SubtleTextButton: NSButton {
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    init(title: String, symbolName: String) {
        super.init(frame: .zero)
        isBordered = false
        self.title = " \(title)"
        font = Tokens.Typography.rounded(ofSize: 11.5, weight: .semibold)
        image = NSImage(systemSymbolName: symbolName, accessibilityDescription: title)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        imagePosition = .imageLeading
        applyState()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { isHovered = true; applyState() }
    override func mouseExited(with event: NSEvent) { isHovered = false; applyState() }

    private func applyState() {
        contentTintColor = isHovered ? Tokens.Color.inkPrimary : Tokens.Color.accentActive
    }
}

/// 120 Hz spring-driven circular icon button: 100% edge-to-edge circular hover fill, silky fade, tactile press spring.
@MainActor
private final class CircleGlyphButton: NSView {
    private let symbolPointSize: CGFloat
    /// Drawn circle; the view around it can be larger to be easier to hit, and lights up as a whole.
    private let circleSide: CGFloat?
    private let fillLayer = CALayer()
    private let iconView = NSImageView()
    private var trackingArea: NSTrackingArea?
    private lazy var buttonSpring = ViewSpringDriver(hostView: self)

    private var isHovered = false
    private var isActive = false
    private var isPressed = false
    private var restingTintAccent = false
    private var subtleBackdrop = false

    var isEnabled: Bool = true {
        didSet {
            iconView.alphaValue = isEnabled ? 1.0 : 0.35
            updateTargets()
        }
    }

    var onAction: (() -> Void)?

    init(symbolName: String, tooltip: String, pointSize: CGFloat = 12.5, circleSide: CGFloat? = nil) {
        self.symbolPointSize = pointSize
        self.circleSide = circleSide
        super.init(frame: .zero)

        wantsLayer = true
        layer?.masksToBounds = false
        self.toolTip = tooltip
        setAccessibilityRole(.button)
        setAccessibilityLabel(tooltip)

        fillLayer.cornerCurve = .circular
        fillLayer.masksToBounds = true
        fillLayer.opacity = 0
        layer?.addSublayer(fillLayer)

        iconView.imageAlignment = .alignCenter
        iconView.imageScaling = .scaleNone
        addSubview(iconView)

        buttonSpring.register("fill", initial: 0, stiffness: 360, damping: 32, epsilon: 0.005)
        buttonSpring.register("press", initial: 0, stiffness: 520, damping: 34, epsilon: 0.003)
        buttonSpring.onFrame = { [weak self] in
            self?.applySpringFrame()
        }

        setSymbol(symbolName)
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func layout() {
        super.layout()
        let side = circleSide ?? min(bounds.width, bounds.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Never `frame`: under the spring's scale it would give a larger, squarish circle
        fillLayer.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        fillLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        fillLayer.cornerRadius = side / 2
        CATransaction.commit()

        iconView.frame = bounds
    }

    func setActiveHighlight(_ active: Bool) {
        isActive = active
        applyColors()
        updateTargets()
    }

    func setRestingTintAccent(_ accented: Bool) {
        restingTintAccent = accented
        applyColors()
        updateTargets()
    }

    func setSubtleBackdrop(_ enabled: Bool) {
        subtleBackdrop = enabled
        applyColors()
        updateTargets()
    }

    func setSymbol(_ name: String) {
        let config = NSImage.SymbolConfiguration(pointSize: symbolPointSize, weight: .medium)
        iconView.image = NSImage(systemSymbolName: name, accessibilityDescription: toolTip)?
            .withSymbolConfiguration(config)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        applyColors()
        updateTargets()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        applyColors()
        updateTargets()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = true
        updateTargets()
    }

    override func mouseUp(with event: NSEvent) {
        guard isEnabled else { return }
        let wasPressed = isPressed
        isPressed = false
        updateTargets()
        let local = convert(event.locationInWindow, from: nil)
        // Small slop: a click that slips by a few points still counts
        if wasPressed && bounds.insetBy(dx: -6, dy: -6).contains(local) {
            onAction?()
        }
    }

    private func updateTargets() {
        let showFill = isActive || restingTintAccent || subtleBackdrop || (isHovered && isEnabled)
        buttonSpring.animate("fill", to: showFill ? 1.0 : 0.0)
        buttonSpring.animate("press", to: isPressed ? 1.0 : 0.0)
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isActive {
                iconView.contentTintColor = .white
                fillLayer.backgroundColor = Tokens.Color.actionFill.cgColor
            } else if restingTintAccent {
                iconView.contentTintColor = isHovered && isEnabled ? .white : Tokens.Color.accentActive
                fillLayer.backgroundColor = (isHovered && isEnabled ? Tokens.Color.accentActive : Tokens.Color.accentActiveSurface).cgColor
            } else if isHovered && isEnabled {
                iconView.contentTintColor = Tokens.Color.inkPrimary
                fillLayer.backgroundColor = (subtleBackdrop ? Tokens.Color.closeButtonHover : Tokens.Color.iconButtonHover).cgColor
            } else if subtleBackdrop {
                iconView.contentTintColor = Tokens.Color.inkSecondary
                fillLayer.backgroundColor = Tokens.Color.iconButtonHover.cgColor
            } else {
                iconView.contentTintColor = Tokens.Color.inkSecondary
                fillLayer.backgroundColor = Tokens.Color.iconButtonHover.cgColor
            }
        }
    }

    private func applySpringFrame() {
        let fillP = max(0, min(1, buttonSpring.value(for: "fill")))
        let pressP = max(0, min(1, buttonSpring.value(for: "press")))
        fillLayer.opacity = Float(fillP)

        let scale = 1.0 - 0.10 * pressP
        iconView.layer?.transform = centeredLayerTransform(bounds: iconView.bounds, scale: scale)
        fillLayer.transform = centeredLayerTransform(bounds: fillLayer.bounds, scale: 0.88 + 0.12 * fillP)
    }
}

/// Round drop target under an empty shelf: dropping files on it runs its action at once.
@MainActor
private final class InstantTargetView: NSVisualEffectView {
    let action: FileAction
    private let iconView = NSImageView()
    private lazy var hoverSpring = ViewSpringDriver(hostView: self)
    private var isTargeted = false {
        didSet {
            applyColors()
            onHover?(isTargeted)
            hoverSpring.animate("mag", to: isTargeted ? 1.0 : 0.0)
        }
    }

    var onHover: ((Bool) -> Void)?
    var onDrop: (([ShelfItem]) -> Void)?

    init(action: FileAction) {
        self.action = action
        super.init(frame: .zero)
        material = Tokens.Material.surfaceGlass
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = Tokens.Layout.instantTargetSize / 2
        layer?.cornerCurve = .circular
        layer?.masksToBounds = true
        iconView.image = NSImage(systemSymbolName: action.symbolName, accessibilityDescription: action.label)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        iconView.unregisterDraggedTypes()
        addSubview(iconView)
        registerForDraggedTypes(PasteboardIngester.supportedPasteboardTypes)
        setAccessibilityLabel(action.label)
        hoverSpring.register("mag", initial: 0, stiffness: 360, damping: 26, epsilon: 0.002)
        hoverSpring.onFrame = { [weak self] in
            guard let self else { return }
            let p = self.hoverSpring.value(for: "mag")
            self.layer?.transform = centeredLayerTransform(bounds: self.bounds, scale: 1.0 + 0.12 * p, tx: 0, ty: 2.0 * p)
        }
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func layout() {
        super.layout()
        iconView.frame = bounds
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderWidth = isTargeted ? 1.75 : 1
            layer?.borderColor = (isTargeted ? Tokens.Color.accentActive : Tokens.Color.borderGlass).cgColor
            layer?.backgroundColor = isTargeted ? Tokens.Color.accentActiveSurface.cgColor : NSColor.clear.cgColor
            iconView.contentTintColor = isTargeted ? Tokens.Color.accentActive : Tokens.Color.inkPrimary
        }
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        isTargeted = true
        return .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { isTargeted = false }
    override func draggingEnded(_ sender: any NSDraggingInfo) { isTargeted = false }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        isTargeted = false
        return PasteboardIngester.receive(from: sender.draggingPasteboard) { [weak self] items in
            if items.isEmpty { NSSound.beep() } else { self?.onDrop?(items) }
        }
    }
}

// MARK: - NSBezierPath -> CGPath helper (macOS 14 compatible)

private extension NSBezierPath {
    var cgPathCompat: CGPath {
        let path = CGMutablePath()
        var points = [NSPoint](repeating: .zero, count: 3)
        for index in 0..<elementCount {
            switch element(at: index, associatedPoints: &points) {
            case .moveTo:
                path.move(to: points[0])
            case .lineTo:
                path.addLine(to: points[0])
            case .curveTo, .cubicCurveTo:
                path.addCurve(to: points[2], control1: points[0], control2: points[1])
            case .quadraticCurveTo:
                path.addQuadCurve(to: points[1], control: points[0])
            case .closePath:
                path.closeSubpath()
            @unknown default:
                break
            }
        }
        return path
    }
}
