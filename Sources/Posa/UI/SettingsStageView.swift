import AppKit

/// Top of the settings: a small pocket that shows what the settings of the open page do.
/// Decorative, except for the words of the folders and updates pages. Still at rest: 0 % CPU.
@MainActor
final class SettingsStageView: NSView {
    enum Scene: Equatable {
        case screen(icon: MenuBarIcon, position: NewShelfPosition)
        case shelf(moves: Bool, docks: Bool)
        case shake(isOn: Bool)
        case droplets([String])
        case words(title: String, detail: String, symbol: String?)
    }

    private typealias Layout = Tokens.Layout

    private var scene: Scene?
    private var isColored = false

    private let wash = CAGradientLayer()
    private let bar = CALayer()
    private let barIcon = CALayer()
    private let clock = SettingsStageView.text(.systemFont(ofSize: 12, weight: .medium))
    private let pocket = CALayer()
    private let back = CAShapeLayer()
    private let front = CAShapeLayer()
    private let files = CALayer()
    private let name = SettingsStageView.text(Tokens.Typography.textCount)
    private let meta = SettingsStageView.text(Tokens.Typography.textMeta)
    private let cursor = CALayer()
    private var droplets: [CALayer] = []
    private let symbol = NSImageView()
    private let title = MenuControl.label("", Tokens.Typography.textGuideTitle)
    private let detail = MenuControl.label("", .systemFont(ofSize: 12.5))
    private let words: NSStackView

    init() {
        words = NSStackView(views: [symbol, title, detail])
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = Layout.guideBandRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true

        pocket.bounds = CGRect(x: 0, y: 0, width: Layout.stagePocketWidth, height: Layout.stagePocketHeight)
        buildPocket()
        if let arrow = NSCursor.arrow.image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            cursor.contents = arrow
            cursor.bounds.size = NSCursor.arrow.image.size
            cursor.anchorPoint = CGPoint(x: 0, y: 1)
        }
        clock.alignmentMode = .right
        clock.string = Self.clockFormat.string(from: Date())
        bar.addSublayer(barIcon)
        bar.addSublayer(clock)
        for item in [wash, pocket, bar, cursor] { layer?.addSublayer(item) }

        words.orientation = .vertical
        words.spacing = 6
        words.translatesAutoresizingMaskIntoConstraints = false
        addSubview(words)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Layout.stageHeight),
            words.centerXAnchor.constraint(equalTo: centerXAnchor),
            words.centerYAnchor.constraint(equalTo: centerYAnchor),
            words.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -32)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    // MARK: State

    /// A change on the open page moves; another page is simply there.
    func show(_ next: Scene, isColored: Bool) {
        guard next != scene || isColored != self.isColored else { return }
        let sameKind = scene.map { Self.kind($0) == Self.kind(next) } ?? false
        let wasShaking = scene == .shake(isOn: true)
        scene = next
        self.isColored = isColored

        if case .words(let text, let info, let icon) = next {
            words.isHidden = false
            title.stringValue = text
            title.font = icon == nil ? Tokens.Typography.textGuideTitle : Tokens.Typography.textGuideStep
            detail.stringValue = info
            detail.isHidden = info.isEmpty
            symbol.image = icon.flatMap { MenuControl.symbol($0, size: 40, weight: .light) }
            symbol.isHidden = icon == nil
        } else {
            words.isHidden = true
        }
        applyColors()
        place(animated: sameKind)
        if next == .shake(isOn: true), !wasShaking { shake() }
    }

    private static func kind(_ scene: Scene) -> Int {
        switch scene {
        case .screen: 0
        case .shelf: 1
        case .shake: 2
        case .droplets: 3
        case .words: 4
        }
    }

    /// Center of the pocket, and its scale. The first page draws a whole screen: its pocket is smaller.
    private var pocketPlace: (center: CGPoint, scale: CGFloat) {
        let middle = bounds.midX, half = Layout.stagePocketHeight / 2
        switch scene {
        case .screen(_, let position):
            let scale = Layout.stageScreenScale, screen = bounds.height - Layout.stageBarHeight, margin: CGFloat = 10
            let x = Layout.stagePocketWidth * scale / 2 + margin, y = half * scale + margin
            let center = switch position {
            case .cursor, .center: CGPoint(x: middle, y: screen / 2)
            case .topLeft: CGPoint(x: x, y: screen - y)
            case .topRight: CGPoint(x: bounds.width - x, y: screen - y)
            case .bottomLeft: CGPoint(x: x, y: y)
            case .bottomRight: CGPoint(x: bounds.width - x, y: y)
            }
            return (center, scale)
        case .droplets: return (CGPoint(x: middle, y: bounds.height + 44 - half), 1)
        case .shelf(_, let docks): return (CGPoint(x: docks ? bounds.width - 41 : middle, y: bounds.height - 22 - half), 1)
        default: return (CGPoint(x: middle, y: bounds.height - 22 - half), 1)
        }
    }

    // MARK: Geometry

    override func layout() {
        super.layout()
        place(animated: false)
    }

    private func place(animated: Bool) {
        guard bounds.width > 0, let scene else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        wash.frame = bounds
        bar.frame = CGRect(x: 0, y: bounds.height - Layout.stageBarHeight, width: bounds.width, height: Layout.stageBarHeight)
        clock.frame = CGRect(x: bounds.width - 166, y: 7, width: 150, height: 16)
        let icon = barIcon.bounds.size
        barIcon.position = CGPoint(x: bounds.width - 30 - clock.preferredFrameSize().width - icon.width / 2, y: Layout.stageBarHeight / 2)
        let gap: CGFloat = 12, side = Layout.stageDropletSize
        let start = bounds.midX - (CGFloat(droplets.count) * (side + gap) - gap) / 2
        for (index, droplet) in droplets.enumerated() {
            droplet.position = CGPoint(x: start + side / 2 + CGFloat(index) * (side + gap), y: 18 + side / 2)
        }

        bar.isHidden = Self.kind(scene) != 0
        pocket.isHidden = Self.kind(scene) == 4
        files.isHidden = Self.kind(scene) == 3
        let place = pocketPlace
        switch scene {
        case .shake: cursor.position = CGPoint(x: bounds.midX + 80, y: bounds.height - 18)
        default: cursor.position = CGPoint(x: place.center.x + 4, y: place.center.y - 6)
        }
        if case .screen(_, .cursor) = scene { cursor.isHidden = false } else { cursor.isHidden = Self.kind(scene) != 2 }
        CATransaction.commit()

        CATransaction.begin()
        CATransaction.setDisableActions(!animated || Tokens.Motion.reduceMotion)
        CATransaction.setAnimationDuration(Tokens.Motion.duration)
        CATransaction.setAnimationTimingFunction(Tokens.Motion.timingFunction())
        pocket.position = place.center
        pocket.transform = CATransform3DMakeScale(place.scale, place.scale, 1)
        CATransaction.commit()
    }

    private func shake() {
        guard !Tokens.Motion.reduceMotion else { return }
        let shake = CAKeyframeAnimation(keyPath: "position.x")
        shake.isAdditive = true
        shake.values = [0, -14, 0, 14, 0]
        shake.duration = 0.45
        shake.repeatCount = 2
        for item in [pocket, cursor] { item.add(shake, forKey: "shake") }
    }

    // MARK: Drawing

    /// Same parts as the real pocket: back, files, front with its name and size.
    private func buildPocket() {
        let width = Layout.stagePocketWidth, height = Layout.stagePocketHeight
        let face = CGRect(x: 0, y: 0, width: width, height: 58), behind = CGRect(x: 0, y: height - 120, width: width, height: 50)
        back.path = PocketShape.path(in: behind.insetBy(dx: 0.75, dy: 0.75), top: 13, bottom: 13)
        front.path = PocketShape.path(in: face.insetBy(dx: 0.75, dy: 0.75), top: 10, bottom: 21)
        front.shadowPath = front.path
        front.shadowColor = .black
        front.shadowRadius = 6
        front.shadowOffset = CGSize(width: 0, height: -3)

        files.frame = pocket.bounds
        for (print, place) in zip([StagePrint.dusk, .sky, .sand], [(20, 7, 14), (-20, 6, -11), (0, 0, 3)] as [(CGFloat, CGFloat, CGFloat)]) {
            let card = print.layer(size: CGSize(width: 72, height: 82), radius: 10)
            card.position = CGPoint(x: width / 2 + place.0, y: height - 41 - place.1)
            card.transform = CATransform3DMakeRotation(-place.2 * .pi / 180, 0, 0, 1)
            files.addSublayer(card)
        }
        name.frame = CGRect(x: 12, y: 30, width: width - 20, height: 17)
        meta.frame = CGRect(x: 12, y: 14, width: width - 16, height: 15)
        for item in [back, files, front, name, meta] { pocket.addSublayer(item) }
    }

    private func buildDroplets(_ symbols: [String]) {
        droplets.forEach { $0.removeFromSuperlayer() }
        droplets = symbols.map { symbol in
            let droplet = CALayer(), side = Layout.stageDropletSize
            droplet.bounds.size = CGSize(width: side, height: side)
            droplet.cornerRadius = side / 2
            droplet.backgroundColor = Tokens.Color.guidePocket.cgColor
            droplet.shadowColor = .black
            droplet.shadowOpacity = 0.16
            droplet.shadowRadius = 5
            droplet.shadowOffset = CGSize(width: 0, height: -2)
            let icon = CALayer()
            Self.draw(MenuControl.symbol(symbol, size: 16), in: icon, color: Tokens.Color.accentActive)
            icon.position = CGPoint(x: side / 2, y: side / 2)
            droplet.addSublayer(icon)
            layer?.addSublayer(droplet)
            return droplet
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
        place(animated: false)
    }

    private func applyColors() {
        let isDark = effectiveAppearance.isDark
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            wash.colors = [Tokens.Color.stageWashBottom.cgColor, Tokens.Color.stageWashTop.cgColor]
            wash.startPoint = CGPoint(x: 0.5, y: 0)
            wash.endPoint = CGPoint(x: 0.5, y: 1)
            bar.backgroundColor = Tokens.Color.guidePocket.cgColor
            clock.foregroundColor = Tokens.Color.inkPrimary.cgColor

            let rim = (isColored ? Tokens.shelfTint(.orange) : Tokens.Color.borderGlass).cgColor
            for (shape, fill) in [(back, Tokens.Color.guidePocketBack), (front, Tokens.Color.guidePocket)] {
                shape.fillColor = fill.cgColor
                shape.strokeColor = rim
                shape.lineWidth = isColored ? 1.75 : 1
            }
            front.shadowOpacity = isDark ? 0.40 : 0.14
            name.foregroundColor = Tokens.Color.inkPrimary.cgColor
            meta.foregroundColor = Tokens.Color.inkSecondary.cgColor
            (name.string, meta.string) = ("3 images", "98 ko")
            meta.fontSize = Tokens.Typography.textMeta.pointSize
            symbol.contentTintColor = Tokens.Color.accentActive
            title.textColor = Tokens.Color.inkPrimary
            detail.textColor = Tokens.Color.inkSecondary

            switch scene {
            case .screen(let icon, _): Self.draw(StatusBarController.image(for: icon), in: barIcon, color: Tokens.Color.accentActive)
            case .shelf(true, _):
                meta.string = "déplacement"
                meta.foregroundColor = Tokens.Color.accentActive.cgColor
            case .droplets: 
                (name.string, meta.string) = ("Déposer ici", "Glisse, ça tombe dedans")
                meta.fontSize = 9.5
            default: break
            }
            if case .droplets(let symbols) = scene { buildDroplets(symbols) } else { buildDroplets([]) }
        }
    }

    private static func text(_ font: NSFont) -> CATextLayer {
        let layer = CATextLayer()
        layer.font = font
        layer.fontSize = font.pointSize
        layer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        layer.truncationMode = .end
        return layer
    }

    /// A layer draws its image later, outside the current appearance: the color is settled now.
    private static func draw(_ image: NSImage?, in layer: CALayer, color: NSColor) {
        guard let image, let ink = NSColor(cgColor: color.cgColor) else { return }
        layer.bounds.size = image.size
        layer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        layer.contents = NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect)
            ink.set()
            rect.fill(using: .sourceIn)
            return true
        }
    }

    private static let clockFormat: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "fr_FR")
        format.dateFormat = "EEE d MMM HH:mm"
        return format
    }()
}

/// The three little landscapes of the pocket, drawn in code (same ones as in `design/refs/menus-poche-v1.html`).
@MainActor
private struct StagePrint {
    let sky: (Int, Int)
    let sun: Int
    let hills: [Int]

    static let dusk = StagePrint(sky: (0x2E2A6E, 0xD77A94), sun: 0xFFE0C2, hills: [0xB8638D, 0x884880, 0x57306B, 0x2A1B40])
    static let sand = StagePrint(sky: (0xF7B26A, 0xFBDCA8), sun: 0xFFF3D6, hills: [0xEE9F58, 0xDA7A42, 0xB75534, 0x7B3428])
    static let sky = StagePrint(sky: (0x5B8DF0, 0xBCD6FF), sun: 0xFFFFFF, hills: [0x8FB5EF, 0x5C8DDB, 0x3564B4, 0x1B3A75])

    func layer(size: CGSize, radius: CGFloat) -> CALayer {
        let bounds = CGRect(origin: .zero, size: size)
        let card = CALayer(), picture = CAGradientLayer()
        card.bounds = bounds
        card.shadowColor = .black
        card.shadowOpacity = 0.24
        card.shadowRadius = 4
        card.shadowOffset = CGSize(width: 0, height: -2)
        card.shadowPath = CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
        picture.frame = bounds
        picture.cornerRadius = radius
        picture.cornerCurve = .continuous
        picture.masksToBounds = true
        picture.allowsEdgeAntialiasing = true
        picture.startPoint = CGPoint(x: 0.5, y: 1)
        picture.endPoint = CGPoint(x: 0.5, y: 0.4)
        picture.colors = [Self.color(sky.0), Self.color(sky.1)]

        // Drawn on a 200 x 200 sheet, top left origin, cut on the sides to fill the print
        let scale = size.height / 200, left = (size.width - size.height) / 2
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: left + x * scale, y: size.height - y * scale) }
        func add(_ path: CGPath, _ color: Int) {
            let shape = CAShapeLayer()
            shape.path = path
            shape.fillColor = Self.color(color)
            picture.addSublayer(shape)
        }
        let center = point(118, 72), sunRadius = 16 * scale
        add(CGPath(ellipseIn: CGRect(x: center.x - sunRadius, y: center.y - sunRadius, width: sunRadius * 2, height: sunRadius * 2), transform: nil), sun)
        for (color, drop) in zip(hills, [0, 23, 45, 68] as [CGFloat]) {
            let hill = CGMutablePath()
            hill.move(to: point(0, 95 + drop))
            hill.addCurve(to: point(110, 87 + drop), control1: point(40, 69 + drop), control2: point(70, 109 + drop))
            hill.addCurve(to: point(200, 99 + drop), control1: point(150, 65 + drop), control2: point(170, 75 + drop))
            hill.addLine(to: point(200, 200))
            hill.addLine(to: point(0, 200))
            hill.closeSubpath()
            add(hill, color)
        }
        let edge = CALayer()
        edge.frame = bounds
        edge.cornerRadius = radius
        edge.cornerCurve = .continuous
        edge.borderWidth = Tokens.Layout.menuCardEdge
        edge.borderColor = .white
        picture.addSublayer(edge)
        card.addSublayer(picture)
        return card
    }

    private static func color(_ hex: Int) -> CGColor {
        CGColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
