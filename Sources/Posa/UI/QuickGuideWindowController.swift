import AppKit

/// Short guide shown at the first launch and from the menu bar: the three gestures are drawn on the pocket itself.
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

/// Three pockets on one Cobalt-washed band, each above its verb and its sentence.
@MainActor
private final class GuideStepsView: NSView {
    private let band = NSView()

    init(steps: [(GuidePocketView.Scene, String, String)]) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        band.wantsLayer = true
        band.layer?.cornerRadius = Tokens.Layout.guideBandRadius
        band.layer?.cornerCurve = .continuous
        band.translatesAutoresizingMaskIntoConstraints = false
        addSubview(band)

        let columns = NSStackView(views: steps.map { scene, verb, sentence in
            let pocket = GuidePocketView(scene: scene)
            let title = NSTextField(labelWithString: verb)
            title.font = Tokens.Typography.textGuideStep
            title.textColor = Tokens.Color.inkPrimary
            let text = NSTextField(wrappingLabelWithString: sentence)
            text.font = .systemFont(ofSize: 12)
            text.textColor = Tokens.Color.inkSecondary
            text.alignment = .center
            text.preferredMaxLayoutWidth = 164
            text.widthAnchor.constraint(lessThanOrEqualToConstant: 164).isActive = true
            let column = NSStackView(views: [pocket, title, text])
            column.orientation = .vertical
            column.alignment = .centerX
            column.spacing = 4
            column.setCustomSpacing(20 + 14, after: pocket)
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
            band.heightAnchor.constraint(equalToConstant: Tokens.Layout.guidePocketHeight + 40),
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

/// Still drawing of the pocket during one gesture. Decorative: the sentence below says the same thing.
@MainActor
private final class GuidePocketView: NSView {
    enum Scene { case empty, dropping, leaving }
    private typealias Layout = Tokens.Layout

    private let scene: Scene
    private let back = CAShapeLayer()
    private let front = CAShapeLayer()
    private let countLine = CALayer()
    private let sizeLine = CALayer()
    private let chip = CALayer()
    private let chipDots = (0..<3).map { _ in CALayer() }
    /// In the pocket, then in the hand: the front one last.
    private let resting: [CALayer]
    private let held: [CALayer]
    private let plus = NSImageView()
    private let cursor = NSImageView()

    init(scene: Scene) {
        self.scene = scene
        // One file goes in, the whole pile comes out
        resting = (0..<(scene == .dropping ? 2 : 0)).map { _ in Self.print() }
        held = (0..<(scene == .leaving ? 3 : (scene == .dropping ? 1 : 0))).map { _ in Self.print() }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.masksToBounds = false
        widthAnchor.constraint(equalToConstant: Layout.guidePocketWidth).isActive = true
        heightAnchor.constraint(equalToConstant: Layout.guidePocketHeight).isActive = true

        front.shadowColor = .black
        front.shadowOffset = CGSize(width: 0, height: -4)
        front.shadowRadius = 9
        countLine.cornerRadius = 2
        sizeLine.cornerRadius = 1.5
        chip.cornerRadius = 7
        for (index, dot) in chipDots.enumerated() {
            dot.cornerRadius = 1
            dot.frame = CGRect(x: 3 + CGFloat(index) * 3, y: 6, width: 2, height: 2)
            chip.addSublayer(dot)
        }
        for item in [back] + resting + [front, countLine, sizeLine, chip] + held { layer?.addSublayer(item) }

        plus.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 18, weight: .medium))
        plus.isHidden = scene != .empty
        for item in [countLine, sizeLine, chip] { item.isHidden = scene == .empty }
        cursor.image = NSCursor.arrow.image
        cursor.isHidden = scene == .empty
        for view in [plus, cursor] { addSubview(view) }

        setAccessibilityElement(false)
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    /// A small print with its white edge, same Cobalt gradient as the app icon.
    private static func print() -> CALayer {
        let size = CGSize(width: Layout.guideCardWidth, height: Layout.guideCardHeight), bounds = CGRect(origin: .zero, size: size)
        let card = CALayer(), picture = CAGradientLayer(), sun = CALayer()
        card.bounds = bounds
        card.shadowColor = .black
        card.shadowOffset = CGSize(width: 0, height: -2)
        card.shadowRadius = 4
        card.shadowPath = CGPath(roundedRect: bounds, cornerWidth: Layout.guideCardRadius, cornerHeight: Layout.guideCardRadius, transform: nil)
        picture.frame = bounds
        picture.cornerRadius = Layout.guideCardRadius
        picture.cornerCurve = .continuous
        picture.borderWidth = 1.5
        picture.startPoint = CGPoint(x: 0, y: 1)
        picture.endPoint = CGPoint(x: 1, y: 0)
        picture.colors = [Tokens.Color.iconGradientTop.cgColor, Tokens.Color.iconGradientBottom.cgColor]
        picture.allowsEdgeAntialiasing = true
        sun.frame = CGRect(x: size.width - 21, y: size.height - 21, width: 10, height: 10)
        sun.cornerRadius = 5
        sun.backgroundColor = NSColor(white: 1, alpha: 0.85).cgColor
        picture.addSublayer(sun)
        card.addSublayer(picture)
        return card
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        func place(_ card: CALayer, _ x: CGFloat, _ y: CGFloat, _ angle: CGFloat) {
            card.position = CGPoint(x: bounds.midX + x, y: y)
            card.transform = CATransform3DMakeRotation(-angle * .pi / 180, 0, 0, 1)
        }
        // Same parts and proportions as the real pocket: back, files, front with name, size and the Cobalt button
        let face = CGRect(x: 0, y: 0, width: bounds.width, height: Layout.guidePocketFrontHeight)
        let behind = CGRect(x: 0, y: face.maxY + 11 - 35, width: bounds.width, height: 35)
        front.path = PocketShape.path(in: face.insetBy(dx: 0.5, dy: 0.5), top: 8, bottom: 16)
        front.shadowPath = front.path
        back.path = PocketShape.path(in: behind.insetBy(dx: 0.5, dy: 0.5), top: 10, bottom: 10)
        plus.frame = face
        countLine.frame = CGRect(x: 12, y: 24, width: 34, height: 4)
        sizeLine.frame = CGRect(x: 12, y: 16, width: 22, height: 3)
        chip.frame = CGRect(x: bounds.width - 26, y: 15, width: 14, height: 14)

        let hand: CGPoint
        switch scene {
        case .empty: return
        case .dropping:
            place(resting[0], -26, 54, -12)
            place(resting[1], -8, 59, -3)
            place(held[0], 40, 92, 9)
            hand = CGPoint(x: bounds.midX + 48, y: 84)
        case .leaving:
            place(held[0], 46, 58, 14)
            place(held[1], 14, 60, -11)
            place(held[2], 30, 66, 3)
            hand = CGPoint(x: bounds.midX + 38, y: 56)
        }
        let arrow = cursor.image?.size ?? .zero
        cursor.frame = CGRect(x: hand.x, y: hand.y - arrow.height, width: arrow.width, height: arrow.height)
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); applyColors() }

    private func applyColors() {
        let isDark = effectiveAppearance.isDark
        effectiveAppearance.performAsCurrentDrawingAppearance {
            // Lit while a file is above it, like the real one
            let isReceiving = scene == .dropping
            front.fillColor = Tokens.Color.guidePocket.cgColor
            front.strokeColor = (isReceiving ? Tokens.Color.accentActive : Tokens.Color.borderGlass).cgColor
            front.lineWidth = isReceiving ? 1.75 : 1
            front.shadowOpacity = isDark ? 0.40 : 0.14
            back.fillColor = Tokens.Color.guidePocketBack.cgColor
            back.strokeColor = Tokens.Color.borderGlass.cgColor
            for card in resting + held {
                card.shadowOpacity = isDark ? 0.45 : 0.24
                card.sublayers?.first?.borderColor = Tokens.Color.pocketCardEdge.cgColor
            }
            countLine.backgroundColor = Tokens.Color.grabberPillHover.cgColor
            sizeLine.backgroundColor = Tokens.Color.grabberPill.cgColor
            chip.backgroundColor = Tokens.Color.actionFill.cgColor
            chipDots.forEach { $0.backgroundColor = .white }
            plus.contentTintColor = Tokens.Color.accentActive
        }
    }
}

// MARK: - Guide Card & Ground Views

/// Ground of the guide.
@MainActor
final class SettingsPaneView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        applyColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); applyColor() }

    private func applyColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Tokens.Color.prefsPaneBackground.cgColor
        }
    }
}

/// Name on the left, native switch on the right. The whole line answers the click.
@MainActor
final class SettingsSwitchRow: NSView {
    private let control = NSSwitch()
    private let onChange: (Bool) -> Void

    init(title: String, isOn: Bool, onChange: @escaping (Bool) -> Void) {
        self.onChange = onChange
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 12.5)
        label.textColor = Tokens.Color.inkPrimary
        control.controlSize = .small
        control.state = isOn ? .on : .off
        control.target = self
        control.action = #selector(changed)
        control.setAccessibilityLabel(title)
        for view in [label, control] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 22),
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: control.leadingAnchor, constant: -12),
            control.trailingAnchor.constraint(equalTo: trailingAnchor),
            control.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { control.performClick(nil) }
    }

    @objc private func changed() { onChange(control.state == .on) }
}

@MainActor
final class SettingsCardView: NSView {
    private var dividers: [NSView] = []

    init(rows: [NSView]) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1.0

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14)
        ])

        for (index, row) in rows.enumerated() {
            let wrapper = NSView()
            wrapper.translatesAutoresizingMaskIntoConstraints = false
            row.translatesAutoresizingMaskIntoConstraints = false
            wrapper.addSubview(row)
            NSLayoutConstraint.activate([
                row.topAnchor.constraint(equalTo: wrapper.topAnchor, constant: 7),
                row.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor, constant: -7),
                row.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
                row.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor)
            ])
            stack.addArrangedSubview(wrapper)
            wrapper.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

            if index < rows.count - 1 {
                let line = NSView()
                line.wantsLayer = true
                line.translatesAutoresizingMaskIntoConstraints = false
                line.heightAnchor.constraint(equalToConstant: 1).isActive = true
                stack.addArrangedSubview(line)
                line.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
                dividers.append(line)
            }
        }
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Tokens.Color.prefsCardBackground.cgColor
            layer?.borderColor = Tokens.Color.prefsCardBorder.cgColor
            for line in dividers {
                line.layer?.backgroundColor = Tokens.Color.prefsCardBorder.cgColor
            }
        }
    }
}
