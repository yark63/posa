import AppKit
import Foundation

// MARK: - 120 Hz Spring-Driven Container View

@MainActor
final class FloatingShelfContainerView: NSView {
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
    var menuButtonFrame: NSRect? { squareCard.menuButtonFrame }
    var onOpenIndex: ((Int) -> Void)?
    var onToggleList: (() -> Void)?
    var onInstantAction: ((FileAction, [ShelfItem]) -> Void)?
    var onDragOutEnded: (([ShelfItem], NSDragOperation) -> Void)?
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
        squareCard.onDragOutEnded = { [weak self] in self?.onDragOutEnded?($0, $1) }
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
            self?.onMenuRequested?()
        }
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

        // 3. Curved Glass Droplets (Instant Actions during drag)
        let instantP = max(0, min(1, spring.value(for: "instant")))
        layoutInstantTargets(progress: instantP, below: squareRect)
    }

    /// Whole footprint of the closed shelf, files included.
    private var pocketRect: NSRect {
        let size = FloatingShelfPanel.restingCardSize
        return NSRect(x: (bounds.width - size.width) / 2, y: bounds.height - Self.cardTopInset - size.height, width: size.width, height: size.height)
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
final class SoftShadowHostView: NSView {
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
