import AppKit

/// Round drop target under an empty shelf: dropping files on it runs its action at once.
@MainActor
final class InstantTargetView: NSVisualEffectView {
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
        return PasteboardIngester.receive(
            from: sender.draggingPasteboard, completion: PasteboardIngester.delivery(keeping: window) { [weak self] in self?.onDrop?($0) }
        )
    }
}
