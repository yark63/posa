import AppKit
import Foundation

/// Pure geometry helper for MacBook hardware notch and external display top-center capsule.
public struct NotchScreenGeometry: Equatable, Sendable {
    public let hasHardwareNotch: Bool
    public let screenFrame: CGRect
    public let notchWidth: CGFloat
    public let barHeight: CGFloat

    /// Invisible trigger frame at rest (sits inside hardware notch or as a 4pt strip at top-center edge).
    public var restingTriggerFrame: CGRect {
        if hasHardwareNotch {
            let width = max(notchWidth, 160)
            let height = max(barHeight, Tokens.Layout.notchHeight)
            return CGRect(
                x: screenFrame.midX - width / 2,
                y: screenFrame.maxY - height,
                width: width,
                height: height
            )
        } else {
            let width: CGFloat = 200
            let height = Tokens.Layout.notchTriggerStripHeight
            return CGRect(
                x: screenFrame.midX - width / 2,
                y: screenFrame.maxY - height,
                width: width,
                height: height
            )
        }
    }

    /// Expanded 1-line `36 pt` dark notch bar frame (never extends below the notch / top bar).
    public func expandedBarFrame(wingWidth: CGFloat) -> CGRect {
        let height = max(Tokens.Layout.notchHeight, hasHardwareNotch ? barHeight : Tokens.Layout.notchHeight)
        let totalWidth: CGFloat
        if hasHardwareNotch {
            totalWidth = notchWidth + (wingWidth * 2)
        } else {
            // Compact external capsule proportional to actual thumbnails + summary pill (no hollow middle gap)
            totalWidth = max(196, wingWidth * 2)
        }
        return CGRect(
            x: screenFrame.midX - totalWidth / 2,
            y: screenFrame.maxY - height,
            width: totalWidth,
            height: height
        )
    }

    @MainActor
    public static func compute(for screen: NSScreen) -> NotchScreenGeometry {
        let topInset = screen.safeAreaInsets.top
        let hasNotch = topInset > 0

        let notchWidth: CGFloat
        if hasNotch,
           let leftArea = screen.auxiliaryTopLeftArea,
           let rightArea = screen.auxiliaryTopRightArea {
            let gap = rightArea.minX - leftArea.maxX
            notchWidth = max(140, min(gap, 280))
        } else {
            notchWidth = hasNotch ? 180 : 0
        }

        return NotchScreenGeometry(
            hasHardwareNotch: hasNotch,
            screenFrame: screen.frame,
            notchWidth: notchWidth,
            barHeight: hasNotch ? max(Tokens.Layout.notchHeight, topInset) : Tokens.Layout.notchHeight
        )
    }
}

/// 1-line `36 pt` hardware-black Notch Shelf (`DESIGN.md` Option B).
/// - Apple continuous squircle bottom corners (`14 pt`) + subtle bottom hairline on dark wallpapers
/// - Full-bleed aspect-fill photo mini-thumbnails (`22×22 pt`) + clean padded tabular-digit summary pill
/// - Fluid `cubic-bezier(0.16, 1, 0.3, 1)` horizontal expansion & collapse
@MainActor
public final class NotchShelfPanel: NSPanel {
    public private(set) var geometry: NotchScreenGeometry
    private let rootView: NotchShelfRootView

    private var currentShelf: Shelf?
    private var isDragHovering = false
    private var currentTargetExpanded = false
    private var currentExpandedFrame: CGRect
    private lazy var expandSpring = ViewSpringDriver(hostView: rootView)

    public var onDropItems: (([ShelfItem], NSScreen?) -> Void)?
    public var onExpandToFloating: ((UUID, NSPoint) -> Void)?
    public var menuProvider: ((Shelf) -> NSMenu?)?
    public var onDragOutEnded: ((Shelf, NSDragOperation) -> Void)?
    public var movesOnDragOut = false { didSet { rootView.movesOnDragOut = movesOnDragOut } }

    public init(screen: NSScreen) {
        let geom = NotchScreenGeometry.compute(for: screen)
        self.geometry = geom
        self.rootView = NotchShelfRootView(geometry: geom)
        self.currentExpandedFrame = geom.expandedBarFrame(wingWidth: 124)

        super.init(
            contentRect: geom.restingTriggerFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false

        contentView = rootView
        configureSpring()
        wireCallbacks()
        applyRestingState(animated: false)
    }

    private func configureSpring() {
        expandSpring.register("expand", initial: 0, stiffness: 320, damping: 29, epsilon: 0.002)
        expandSpring.onFrame = { [weak self] in
            self?.applySpringFrame()
        }
        expandSpring.onSettled = { [weak self] in
            guard let self else { return }
            if !self.currentTargetExpanded {
                self.setFrame(self.geometry.restingTriggerFrame, display: true, animate: false)
            }
        }
    }

    private func applySpringFrame() {
        let p = max(0, min(1, expandSpring.value(for: "expand")))
        rootView.applySpringExpansion(progress: p, isDragHovering: isDragHovering)
    }

    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    public func updateGeometry(for screen: NSScreen) {
        geometry = NotchScreenGeometry.compute(for: screen)
        rootView.updateGeometry(geometry)
        syncPresentation(animated: false)
    }

    public func update(with shelf: Shelf?) {
        currentShelf = shelf
        rootView.update(with: shelf)
        syncPresentation(animated: true)
    }

    private func wireCallbacks() {
        rootView.onDragHoverChanged = { [weak self] hovering in
            guard let self else { return }
            self.isDragHovering = hovering
            self.syncPresentation(animated: true)
        }
        rootView.onDropItems = { [weak self] items in
            guard let self else { return }
            self.isDragHovering = false
            self.onDropItems?(items, self.screen)
        }
        rootView.onClickExpand = { [weak self] in
            guard let self, let shelf = self.currentShelf else { return }
            let anchor = NSPoint(x: self.frame.midX, y: self.frame.minY - 12)
            self.onExpandToFloating?(shelf.id, anchor)
        }
        rootView.menuProvider = { [weak self] in self?.menuProvider?($0) }
        rootView.onDragOutEnded = { [weak self] in self?.onDragOutEnded?($0, $1) }
    }

    private func syncPresentation(animated: Bool) {
        let shouldExpand = isDragHovering || (currentShelf != nil && currentShelf?.isEmpty == false)
        if shouldExpand {
            applyExpandedState(animated: animated)
        } else {
            applyRestingState(animated: animated)
        }
    }

    private func applyRestingState(animated: Bool) {
        currentTargetExpanded = false
        hasShadow = false
        if !animated {
            expandSpring.snap("expand", to: 0.0)
            setFrame(geometry.restingTriggerFrame, display: true, animate: false)
            return
        }
        expandSpring.animate("expand", to: 0.0, stiffness: 420, damping: 34)
    }

    private func applyExpandedState(animated: Bool) {
        currentTargetExpanded = true
        hasShadow = true
        let wingWidth: CGFloat = (currentShelf?.isEmpty == false) ? 124 : 96
        let target = geometry.expandedBarFrame(wingWidth: wingWidth)
        currentExpandedFrame = target
        setFrame(target, display: true, animate: false)

        if !animated {
            expandSpring.snap("expand", to: 1.0)
            return
        }
        expandSpring.animate("expand", to: 1.0, stiffness: 300, damping: 27)
    }
}

// MARK: - Notch Shelf Root View

@MainActor
private final class NotchShelfRootView: NSView, NSDraggingSource {
    private var geometry: NotchScreenGeometry
    private var shelf: Shelf?
    private var isExpanded = false
    private var isPointerHovered = false
    private var trackingArea: NSTrackingArea?
    private var mouseDownPoint: NSPoint?

    private let backgroundView = NSView()
    private let leftThumbStack = NSStackView()
    private let rightWingStack = NSStackView()
    private let statusDot = NSView()
    private let summaryPill = NotchSummaryPillView()

    var onDragHoverChanged: ((Bool) -> Void)?
    var onDropItems: (([ShelfItem]) -> Void)?
    var onClickExpand: (() -> Void)?
    var menuProvider: ((Shelf) -> NSMenu?)?
    var onDragOutEnded: ((Shelf, NSDragOperation) -> Void)?
    var movesOnDragOut = false

    init(geometry: NotchScreenGeometry) {
        self.geometry = geometry
        super.init(frame: .zero)

        wantsLayer = true
        // Minimal alpha (0.001) ensures AppKit hit-tests draggingEntered on transparent resting hotzone
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.001).cgColor

        registerForDraggedTypes(PasteboardIngester.supportedPasteboardTypes)
        buildHierarchy()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    func updateGeometry(_ newGeometry: NotchScreenGeometry) {
        geometry = newGeometry
        needsLayout = true
    }

    private func buildHierarchy() {
        backgroundView.wantsLayer = true
        backgroundView.layer?.backgroundColor = Tokens.Color.surfaceNotch.cgColor
        backgroundView.layer?.cornerRadius = Tokens.Layout.notchBottomCornerRadius
        backgroundView.layer?.cornerCurve = .continuous
        backgroundView.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        backgroundView.layer?.masksToBounds = true
        backgroundView.layer?.borderWidth = 0.5
        backgroundView.layer?.borderColor = Tokens.Color.notchHairline.cgColor
        backgroundView.alphaValue = 0
        addSubview(backgroundView)

        leftThumbStack.orientation = .horizontal
        leftThumbStack.alignment = .centerY
        leftThumbStack.spacing = 5
        leftThumbStack.translatesAutoresizingMaskIntoConstraints = false
        backgroundView.addSubview(leftThumbStack)

        rightWingStack.orientation = .horizontal
        rightWingStack.alignment = .centerY
        rightWingStack.spacing = 6
        rightWingStack.translatesAutoresizingMaskIntoConstraints = false
        backgroundView.addSubview(rightWingStack)

        statusDot.wantsLayer = true
        statusDot.layer?.backgroundColor = Tokens.Color.accentNotchDot.cgColor
        statusDot.layer?.cornerRadius = Tokens.Layout.notchDotSize / 2
        statusDot.translatesAutoresizingMaskIntoConstraints = false
        statusDot.widthAnchor.constraint(equalToConstant: Tokens.Layout.notchDotSize).isActive = true
        statusDot.heightAnchor.constraint(equalToConstant: Tokens.Layout.notchDotSize).isActive = true

        summaryPill.translatesAutoresizingMaskIntoConstraints = false

        rightWingStack.addArrangedSubview(statusDot)
        rightWingStack.addArrangedSubview(summaryPill)

        NSLayoutConstraint.activate([
            leftThumbStack.leadingAnchor.constraint(equalTo: backgroundView.leadingAnchor, constant: Tokens.Spacing.lg),
            leftThumbStack.centerYAnchor.constraint(equalTo: backgroundView.centerYAnchor),

            rightWingStack.trailingAnchor.constraint(equalTo: backgroundView.trailingAnchor, constant: -Tokens.Spacing.lg),
            rightWingStack.centerYAnchor.constraint(equalTo: backgroundView.centerYAnchor)
        ])
    }

    override func layout() {
        super.layout()
        applyCurrentBarFrame()
    }

    private var currentExpansionProgress: CGFloat = 0

    func applySpringExpansion(progress: CGFloat, isDragHovering: Bool) {
        currentExpansionProgress = progress
        self.isExpanded = progress > 0.05
        applyCurrentBarFrame()

        backgroundView.alphaValue = min(1.0, progress * 1.35)
        let contentAlpha = max(0, min(1, (progress - 0.25) / 0.75))
        leftThumbStack.alphaValue = contentAlpha
        rightWingStack.alphaValue = contentAlpha
        statusDot.alphaValue = (isDragHovering || (shelf?.isEmpty == false)) ? 1.0 : 0.65

        if isDragHovering && (shelf == nil || shelf?.isEmpty == true) {
            summaryPill.setText("Déposer")
        }
        summaryPill.setHighlighted(isDragHovering || isPointerHovered)
    }

    private func applyCurrentBarFrame() {
        // Pure GPU width interpolation inside the panel: 120 Hz silky horizontal bloom out from the notch center!
        let minWidth = geometry.hasHardwareNotch ? max(geometry.notchWidth, 140) : 84
        let fullWidth = bounds.width
        let liveWidth = minWidth + (fullWidth - minWidth) * currentExpansionProgress
        let liveHeight = bounds.height
        backgroundView.frame = CGRect(
            x: (fullWidth - liveWidth) / 2,
            y: bounds.height - liveHeight,
            width: liveWidth,
            height: liveHeight
        )
    }

    func update(with newShelf: Shelf?) {
        self.shelf = newShelf
        leftThumbStack.arrangedSubviews.forEach {
            leftThumbStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }

        guard let shelf, !shelf.isEmpty else {
            summaryPill.setText("Déposer")
            toolTip = nil
            return
        }

        summaryPill.setText(shelf.notchSummary)
        toolTip = "Clique pour déplier · Glisse pour tout sortir"

        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let thumbSide = Tokens.Layout.notchMiniThumbSize

        for item in shelf.items.prefix(Tokens.Layout.notchMaxVisibleThumbs) {
            let thumbView = NotchMiniThumbView(item: item, side: thumbSide, scale: scale)
            leftThumbStack.addArrangedSubview(thumbView)
        }
    }

    // MARK: - Subtle Hover Feedback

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
        guard isExpanded else { return }
        isPointerHovered = true
        summaryPill.setHighlighted(true)
    }

    override func mouseExited(with event: NSEvent) {
        isPointerHovered = false
        summaryPill.setHighlighted(false)
    }

    // MARK: - Click to Expand / Drag Entire Stack Out

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isExpanded else { return nil }
        return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) {
        guard isExpanded else { return }
        mouseDownPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isExpanded,
              let start = mouseDownPoint,
              let shelf, !shelf.isEmpty else { return }

        let current = convert(event.locationInWindow, from: nil)
        guard hypot(current.x - start.x, current.y - start.y) >= 4.0 else { return }
        mouseDownPoint = nil

        let dragItems: [NSDraggingItem] = shelf.items.enumerated().map { idx, item in
            let dragItem = NSDraggingItem(pasteboardWriter: item.makePasteboardWriter(inBatch: shelf.items.count > 1))
            let offset = CGFloat(min(idx, 4)) * 3.0
            let iconSize = CGSize(width: 44, height: 44)
            let frame = NSRect(x: current.x - 22 + offset, y: current.y - 22 - offset, width: iconSize.width, height: iconSize.height)
            let image: NSImage
            if let fileURL = item.fileURL {
                image = NSWorkspace.shared.icon(forFile: fileURL.path)
            } else {
                image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil) ?? NSImage()
            }
            image.size = iconSize
            dragItem.setDraggingFrame(frame, contents: image)
            return dragItem
        }
        beginDraggingSession(with: dragItems, event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        if mouseDownPoint != nil, isExpanded, shelf?.isEmpty == false {
            mouseDownPoint = nil
            onClickExpand?()
        }
        mouseDownPoint = nil
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        // Originals stay in their folder unless the user ticked "Déplacer"
        movesOnDragOut && context == .outsideApplication ? [.move, .copy, .generic] : .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        guard !operation.isEmpty, let shelf else { return }
        onDragOutEnded?(shelf, operation)
    }

    // MARK: - NSDraggingDestination

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        // Put back where they come from (every screen shows the same notch shelf), files have not left:
        // accepted, the drop would count as an exit and close the shelf
        guard !(sender.draggingSource is NotchShelfRootView) else { return [] }
        onDragHoverChanged?(true)
        return .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        onDragHoverChanged?(false)
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        onDragHoverChanged?(false)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let taken = PasteboardIngester.receive(from: sender.draggingPasteboard) { [weak self] items in
            guard !items.isEmpty else {
                NSSound.beep()
                return
            }
            self?.onDropItems?(items)
        }
        if !taken { onDragHoverChanged?(false) }
        return taken
    }

    // MARK: - Context Menu

    override func menu(for event: NSEvent) -> NSMenu? {
        guard isExpanded, let shelf, !shelf.isEmpty else { return nil }
        return menuProvider?(shelf)
    }
}

// MARK: - Notch Subviews

@MainActor
private final class NotchMiniThumbView: NSView {
    private let item: ShelfItem
    private let imageLayer = CALayer()
    private let iconView = NSImageView()

    init(item: ShelfItem, side: CGFloat, scale: CGFloat) {
        self.item = item
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))

        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: side).isActive = true
        heightAnchor.constraint(equalToConstant: side).isActive = true

        wantsLayer = true
        layer?.cornerRadius = Tokens.Layout.notchMiniThumbRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 0.75
        layer?.borderColor = Tokens.Color.notchThumbBorder.cgColor
        layer?.backgroundColor = NSColor(white: 1.0, alpha: 0.08).cgColor

        if item.isImageFile {
            imageLayer.frame = bounds
            imageLayer.contentsGravity = .resizeAspectFill
            imageLayer.masksToBounds = true
            layer?.addSublayer(imageLayer)
        } else {
            iconView.frame = bounds.insetBy(dx: 2, dy: 2)
            iconView.autoresizingMask = [.width, .height]
            iconView.imageScaling = .scaleProportionallyUpOrDown
            addSubview(iconView)
        }

        ThumbnailLoader.shared.loadThumbnail(
            for: item,
            pointSize: CGSize(width: side, height: side),
            scale: scale
        ) { [weak self] image, _ in
            guard let self else { return }
            if self.item.isImageFile {
                self.imageLayer.contents = image.cgImage(forProposedRect: nil, context: nil, hints: nil) ?? image
            } else {
                self.iconView.image = image
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func layout() {
        super.layout()
        imageLayer.frame = bounds
    }
}

@MainActor
private final class NotchSummaryPillView: NSView {
    private let label = NSTextField(labelWithString: "Déposer")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = Tokens.Color.notchPillBackground.cgColor

        label.font = Tokens.Typography.textNotch
        label.textColor = Tokens.Color.notchInkPrimary
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 2.5),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2.5),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    func setText(_ text: String) {
        label.stringValue = text
    }

    func setHighlighted(_ highlighted: Bool) {
        layer?.backgroundColor = highlighted
            ? NSColor(white: 1.0, alpha: 0.20).cgColor
            : Tokens.Color.notchPillBackground.cgColor
    }
}
