import AppKit

/// Short guide shown at the first launch and from the menu bar: the three gestures are drawn on the pebble itself.
/// Released on close.
@MainActor
final class QuickGuideWindowController: NSWindowController, NSWindowDelegate {
    struct Content {
        var newShelfShortcut: String?
        var opensOnShake: Bool
    }

    private static let width: CGFloat = 600
    private static let margin: CGFloat = 24
    private static var innerWidth: CGFloat { width - margin * 2 }

    private let onClose: () -> Void

    init(
        content guide: Content,
        onShakeChange: @escaping (Bool) -> Void,
        onTry: @escaping () -> Void,
        onSettings: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.onClose = onClose
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 480),
            styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.title = "Bien démarrer avec Posa"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self

        let headline = NSTextField(labelWithString: "Pose tes fichiers, reprends-les plus loin.")
        headline.font = Tokens.Typography.textGuideTitle
        headline.textColor = Tokens.Color.inkPrimary

        let open = guide.newShelfShortcut.map { "\($0), ou l'icône de Posa en haut de l'écran." } ?? "Clique sur l'icône de Posa, en haut de l'écran."
        let steps = GuideStepsView(steps: [
            (.empty, "Ouvre", open),
            (.dropping, "Pose", "Glisse dessus fichiers, photos, liens ou textes. Les originaux ne bougent pas."),
            (.leaving, "Ressors", "Glisse la pile où tu veux. Posa copie, sauf si tu choisis « Déplacer ».")
        ])

        let tips = SettingsCardView(rows: [
            SettingsSwitchRow(
                title: "Secouer la souris en glissant un fichier ouvre une étagère",
                isOn: guide.opensOnShake, onChange: onShakeChange
            ),
            Self.tip("Voir chaque fichier", "Clique sur la pile"),
            Self.tip("ZIP, images, AirDrop, renommer, couleurs", "Bouton bleu ••• ou clic droit")
        ])

        let settings = ActionButton(title: "Ouvrir les réglages", onClick: onSettings)
        let start = ActionButton(title: "Essayer une étagère", onClick: { [weak window] in
            window?.close()
            onTry()
        })
        start.keyEquivalent = "\r"
        for button in [settings, start] { button.controlSize = .large }
        let buttons = NSStackView(views: [settings, NSView(), start])

        let stack = NSStackView(views: [headline, steps, tips, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 20
        stack.translatesAutoresizingMaskIntoConstraints = false
        for view in [steps, tips, buttons] { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }

        let root = SettingsPaneView()
        window.contentView = root
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            // Clear of the traffic lights
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 44),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Self.margin),
            stack.widthAnchor.constraint(equalToConstant: Self.innerWidth)
        ])
        window.setContentSize(NSSize(width: Self.width, height: ceil(stack.fittingSize.height) + 44 + Self.margin))
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    private static func tip(_ what: String, _ how: String) -> NSView {
        let title = NSTextField(labelWithString: what)
        title.font = .systemFont(ofSize: 12.5)
        title.textColor = Tokens.Color.inkPrimary
        let gesture = NSTextField(labelWithString: how)
        gesture.font = .systemFont(ofSize: 12.5)
        gesture.textColor = Tokens.Color.inkSecondary
        let row = NSStackView(views: [title, NSView(), gesture])
        row.heightAnchor.constraint(equalToConstant: 22).isActive = true
        return row
    }

    func windowWillClose(_ notification: Notification) { onClose() }
}

/// Three pebbles on one Cobalt-washed band, each above its verb and its sentence.
@MainActor
private final class GuideStepsView: NSView {
    private let band = NSView()

    init(steps: [(GuidePebbleView.Scene, String, String)]) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        band.wantsLayer = true
        band.layer?.cornerRadius = Tokens.Layout.guideBandRadius
        band.layer?.cornerCurve = .continuous
        band.translatesAutoresizingMaskIntoConstraints = false
        addSubview(band)

        let columns = NSStackView(views: steps.map { scene, verb, sentence in
            let pebble = GuidePebbleView(scene: scene)
            let title = NSTextField(labelWithString: verb)
            title.font = Tokens.Typography.textGuideStep
            title.textColor = Tokens.Color.inkPrimary
            let text = NSTextField(wrappingLabelWithString: sentence)
            text.font = .systemFont(ofSize: 12)
            text.textColor = Tokens.Color.inkSecondary
            text.alignment = .center
            text.preferredMaxLayoutWidth = 164
            text.widthAnchor.constraint(lessThanOrEqualToConstant: 164).isActive = true
            let column = NSStackView(views: [pebble, title, text])
            column.orientation = .vertical
            column.alignment = .centerX
            column.spacing = 4
            column.setCustomSpacing(20 + 14, after: pebble)
            return column
        })
        columns.orientation = .horizontal
        columns.alignment = .top
        columns.distribution = .fillEqually
        columns.spacing = 0
        columns.translatesAutoresizingMaskIntoConstraints = false
        addSubview(columns)

        NSLayoutConstraint.activate([
            band.topAnchor.constraint(equalTo: topAnchor),
            band.leadingAnchor.constraint(equalTo: leadingAnchor),
            band.trailingAnchor.constraint(equalTo: trailingAnchor),
            band.heightAnchor.constraint(equalToConstant: Tokens.Layout.guidePebbleHeight + 40),
            columns.topAnchor.constraint(equalTo: topAnchor, constant: 20),
            columns.leadingAnchor.constraint(equalTo: leadingAnchor),
            columns.trailingAnchor.constraint(equalTo: trailingAnchor),
            columns.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); applyColors() }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            band.layer?.backgroundColor = Tokens.Color.accentActiveSurface.cgColor
        }
    }
}

/// Still drawing of the pebble during one gesture. Decorative: the sentence below says the same thing.
@MainActor
private final class GuidePebbleView: NSView {
    enum Scene { case empty, dropping, leaving }
    private typealias Layout = Tokens.Layout

    private let scene: Scene
    private let shell = CALayer()
    private let ring = CALayer()
    private let grabber = CALayer()
    private let countLine = CALayer()
    private let sizeLine = CALayer()
    private let chip = CALayer()
    private let chipDots = (0..<3).map { _ in CALayer() }
    private let rearCard2 = CALayer()
    private let rearCard1 = CALayer()
    private let photo = CAGradientLayer()
    private let plus = NSImageView()
    private let photoIcon = NSImageView()
    private let cursor = NSImageView()

    init(scene: Scene) {
        self.scene = scene
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.masksToBounds = false
        widthAnchor.constraint(equalToConstant: Layout.guidePebbleWidth).isActive = true
        heightAnchor.constraint(equalToConstant: Layout.guidePebbleHeight).isActive = true

        shell.cornerRadius = Layout.guidePebbleRadius
        ring.cornerRadius = Layout.guidePreviewRadius
        ring.borderWidth = 1
        shell.borderWidth = 1
        grabber.cornerRadius = 1.5
        photo.cornerRadius = 12
        photo.startPoint = CGPoint(x: 0, y: 1)
        photo.endPoint = CGPoint(x: 1, y: 0)
        for (card, radius) in [(rearCard2, 8.0), (rearCard1, 10.0)] {
            card.cornerRadius = radius
            card.borderWidth = 0.75
        }
        for item in [shell, photo] as [CALayer] {
            item.shadowColor = NSColor.black.cgColor
            item.shadowOffset = CGSize(width: 0, height: -4)
            item.shadowRadius = 9
        }
        countLine.cornerRadius = 2
        sizeLine.cornerRadius = 1.5
        chip.cornerRadius = 7
        chipDots.forEach { $0.cornerRadius = 1; chip.addSublayer($0) }
        for item in [shell, ring, grabber, countLine, sizeLine, chip, rearCard2, rearCard1, photo] as [CALayer] {
            item.cornerCurve = .continuous
            layer?.addSublayer(item)
        }
        // One file goes in, the whole pile comes out
        rearCard1.isHidden = scene != .leaving
        rearCard2.isHidden = scene != .leaving
        photo.isHidden = scene == .empty

        plus.image = Self.symbol("plus", size: 22)
        plus.isHidden = scene != .empty
        photoIcon.image = Self.symbol("photo", size: 20)
        photoIcon.contentTintColor = .white
        photoIcon.isHidden = scene == .empty
        cursor.image = NSCursor.arrow.image
        cursor.isHidden = scene == .empty
        for view in [plus, photoIcon, cursor] { addSubview(view) }

        setAccessibilityElement(false)
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private static func symbol(_ name: String, size: CGFloat) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: size, weight: .medium))
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let pad = Layout.guidePebblePadding
        shell.frame = bounds
        shell.shadowPath = CGPath(roundedRect: bounds, cornerWidth: Layout.guidePebbleRadius, cornerHeight: Layout.guidePebbleRadius, transform: nil)
        grabber.frame = CGRect(x: bounds.midX - 11, y: bounds.maxY - 10, width: 22, height: 3)
        // Same parts as the real pebble: handle, preview, lip with count, size and the Cobalt button
        let preview = CGRect(x: pad, y: 27, width: bounds.width - pad * 2, height: bounds.height - 27 - 16)
        ring.frame = preview
        plus.frame = preview
        countLine.frame = CGRect(x: 11, y: 15, width: 30, height: 4)
        sizeLine.frame = CGRect(x: 11, y: 8, width: 20, height: 3)
        chip.frame = CGRect(x: bounds.width - 24, y: 7, width: 14, height: 14)
        for (index, dot) in chipDots.enumerated() {
            dot.frame = CGRect(x: 3 + CGFloat(index) * 3, y: 6, width: 2, height: 2)
        }

        // The card in hand crosses the edge of the pebble: coming in from above, going out below
        let rest = CGRect(x: bounds.midX - 32, y: preview.midY - 26, width: 64, height: 52)
        let held: CGRect
        switch scene {
        case .empty: held = rest
        case .dropping: held = rest.offsetBy(dx: 40, dy: 14)
        case .leaving: held = rest.offsetBy(dx: 42, dy: -20)
        }
        rearCard1.frame = CGRect(x: held.minX + 5, y: held.maxY - 26, width: held.width - 10, height: 31)
        rearCard2.frame = CGRect(x: held.minX + 11, y: held.maxY - 21, width: held.width - 22, height: 31)
        photo.frame = held
        photo.shadowPath = CGPath(roundedRect: photo.bounds, cornerWidth: 12, cornerHeight: 12, transform: nil)
        photoIcon.frame = held
        let arrow = cursor.image?.size ?? .zero
        cursor.frame = CGRect(x: held.maxX - 22, y: held.minY - arrow.height + 18, width: arrow.width, height: arrow.height)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); applyColors() }

    private func applyColors() {
        let isDark = effectiveAppearance.isDark
        effectiveAppearance.performAsCurrentDrawingAppearance {
            shell.backgroundColor = Tokens.Color.guidePebble.cgColor
            shell.borderColor = Tokens.Color.borderGlass.cgColor
            shell.shadowOpacity = isDark ? 0.40 : 0.14
            photo.shadowOpacity = isDark ? 0.45 : 0.24
            grabber.backgroundColor = Tokens.Color.grabberPill.cgColor
            // Lit while a file is above it, like the real one
            let isReceiving = scene == .dropping
            ring.backgroundColor = Tokens.Color.accentActive.withAlphaComponent(isReceiving ? 0.20 : 0.07).cgColor
            ring.borderColor = Tokens.Color.accentActive.withAlphaComponent(isReceiving ? 0.65 : 0.20).cgColor
            countLine.backgroundColor = Tokens.Color.grabberPillHover.cgColor
            sizeLine.backgroundColor = Tokens.Color.grabberPill.cgColor
            chip.backgroundColor = Tokens.Color.accentActive.cgColor
            chipDots.forEach { $0.backgroundColor = NSColor.white.cgColor }
            plus.contentTintColor = Tokens.Color.accentActive
            rearCard2.backgroundColor = Tokens.Color.stackRearCardSecondary.cgColor
            rearCard2.borderColor = Tokens.Color.borderTile.cgColor
            rearCard1.backgroundColor = Tokens.Color.stackRearCardPrimary.cgColor
            rearCard1.borderColor = Tokens.Color.borderTile.cgColor
            // Same Cobalt gradient as the app icon
            photo.colors = [Tokens.Color.iconGradientTop.cgColor, Tokens.Color.iconGradientBottom.cgColor]
        }
    }
}
