import AppKit

/// 120 Hz spring-driven circular icon button: 100% edge-to-edge circular hover fill, silky fade, tactile press spring.
@MainActor
final class CircleGlyphButton: NSView {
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
        let showFill = isActive || subtleBackdrop || (isHovered && isEnabled)
        buttonSpring.animate("fill", to: showFill ? 1.0 : 0.0)
        buttonSpring.animate("press", to: isPressed ? 1.0 : 0.0)
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isActive {
                iconView.contentTintColor = .white
                fillLayer.backgroundColor = Tokens.Color.actionFill.cgColor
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
