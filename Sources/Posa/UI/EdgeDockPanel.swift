import AppKit
import Foundation

/// Quiet 10×54 pt frosted tab docked flush to the left or right screen edge.
/// Slides gently out of the screen edge on dock, and uses a brief 60 ms hover-intent debounce
/// (or immediate drag-over / click) to glide the floating square back out.
@MainActor
public final class EdgeDockPanel: NSPanel {
    public let shelfID: UUID
    public let edge: DockEdge
    /// Screen of the tab, and its height on it from 0 to 1: found again when the screens change.
    private(set) var displayID: CGDirectDisplayID
    private(set) var heightRatio: CGFloat

    public var onUndock: (() -> Void)?
    public var onDropItems: (([ShelfItem]) -> Void)?

    public init(shelfID: UUID, edge: DockEdge, screen: NSScreen, midY: CGFloat) {
        self.shelfID = shelfID
        self.edge = edge

        let frame = Self.frame(edge: edge, screen: screen.frame, visible: screen.visibleFrame, midY: midY)
        displayID = screen.displayID
        heightRatio = Self.ratio(of: frame.midY, in: screen.visibleFrame)

        super.init(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false

        let tabView = EdgeDockTabView(frame: NSRect(origin: .zero, size: frame.size), edge: edge)
        tabView.onUndock = { [weak self] in self?.onUndock?() }
        tabView.onDropItems = { [weak self] items in self?.onDropItems?(items) }
        contentView = tabView
    }

    static func frame(edge: DockEdge, screen: NSRect, visible: NSRect, midY: CGFloat) -> NSRect {
        let size = NSSize(width: Tokens.Layout.edgeTabWidth, height: Tokens.Layout.edgeTabHeight)
        let y = max(visible.minY + 24, min(midY - size.height / 2, visible.maxY - size.height - 24))
        return NSRect(origin: NSPoint(x: edge == .right ? screen.maxX - size.width : screen.minX, y: y), size: size)
    }

    private static func ratio(of midY: CGFloat, in visible: NSRect) -> CGFloat {
        visible.height > 0 ? (midY - visible.minY) / visible.height : 0.5
    }

    /// Back against its edge once screens were unplugged, moved or resized.
    func move(to screen: NSScreen, midY: CGFloat) {
        setFrame(Self.frame(edge: edge, screen: screen.frame, visible: screen.visibleFrame, midY: midY), display: true)
        displayID = screen.displayID
        heightRatio = Self.ratio(of: frame.midY, in: screen.visibleFrame)
    }

    private var slideDriver: ViewSpringDriver?

    public func presentAnimated() {
        orderFrontRegardless()
        guard let tabView = contentView else { return }

        if Tokens.Motion.reduceMotion {
            tabView.alphaValue = 1.0
            tabView.layer?.transform = CATransform3DIdentity
            return
        }

        let driver = ViewSpringDriver(hostView: tabView)
        driver.register("slide", initial: 0.0, stiffness: 320, damping: 28, epsilon: 0.002)
        let edgeDir: CGFloat = (edge == .right) ? 1.0 : -1.0
        driver.onFrame = { [weak tabView, weak driver] in
            guard let tabView, let driver else { return }
            let p = max(0, min(1, driver.value(for: "slide")))
            tabView.alphaValue = p
            let tx = edgeDir * Tokens.Layout.edgeTabWidth * (1.0 - p)
            tabView.layer?.transform = centeredLayerTransform(bounds: tabView.bounds, tx: tx)
        }
        self.slideDriver = driver
        driver.snap("slide", to: 0.0)
        driver.animate("slide", to: 1.0)
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}

@MainActor
private final class EdgeDockTabView: NSVisualEffectView {
    private let edge: DockEdge
    private let washLayer = CALayer()
    private let gripLayer = CALayer()
    private var trackingArea: NSTrackingArea?
    private var hoverIntentTask: Task<Void, Never>?

    var onUndock: (() -> Void)?
    var onDropItems: (([ShelfItem]) -> Void)?

    init(frame frameRect: NSRect, edge: DockEdge) {
        self.edge = edge
        super.init(frame: frameRect)

        material = Tokens.Material.edgeTabGlass
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerRadius = Tokens.Layout.edgeTabCornerRadius
        layer?.cornerCurve = .continuous
        layer?.maskedCorners = (edge == .right)
            ? [.layerMinXMinYCorner, .layerMinXMaxYCorner]
            : [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        layer?.borderWidth = 1.0

        layer?.insertSublayer(washLayer, at: 0)
        gripLayer.cornerRadius = Tokens.Layout.edgeTabGripWidth / 2
        layer?.addSublayer(gripLayer)

        registerForDraggedTypes(PasteboardIngester.supportedPasteboardTypes)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Afficher l'étagère Posa rangée sur le bord")
        applyAppearanceColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func layout() {
        super.layout()
        washLayer.frame = bounds
        gripLayer.frame = CGRect(
            x: (bounds.width - Tokens.Layout.edgeTabGripWidth) / 2,
            y: (bounds.height - Tokens.Layout.edgeTabGripHeight) / 2,
            width: Tokens.Layout.edgeTabGripWidth,
            height: Tokens.Layout.edgeTabGripHeight
        )
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearanceColors()
    }

    private func applyAppearanceColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            washLayer.backgroundColor = Tokens.Color.glassWash.cgColor
            layer?.borderColor = Tokens.Color.borderGlass.cgColor
            gripLayer.backgroundColor = Tokens.Color.edgeTabGrip.cgColor
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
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
        // Brief 60 ms hover-intent avoids accidental flicker when grazing the screen edge
        hoverIntentTask?.cancel()
        hoverIntentTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            self?.onUndock?()
        }
    }

    override func mouseExited(with event: NSEvent) {
        hoverIntentTask?.cancel()
        hoverIntentTask = nil
    }

    override func mouseDown(with event: NSEvent) {
        hoverIntentTask?.cancel()
        onUndock?()
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        hoverIntentTask?.cancel()
        onUndock?()
        return .copy
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        return PasteboardIngester.receive(
            from: sender.draggingPasteboard, completion: PasteboardIngester.delivery(keeping: window) { [weak self] in self?.onDropItems?($0) }
        )
    }
}
