import AppKit

// Pieces shared by the two Liquid Glass menus: the one under the menu bar icon and the one behind the three dots.

/// A view that lights up under the pointer.
@MainActor
protocol HoverHighlight: NSView {
    func endHover()
}

/// One lit view at a time. AppKit forgets `mouseExited` when a list scrolls or a menu opens: without this,
/// lines stay lit behind the pointer.
@MainActor
enum HoverFocus {
    private static weak var current: (any HoverHighlight)?

    static func enter(_ view: any HoverHighlight) {
        if let current, current !== view { current.endHover() }
        current = view
    }

    /// To call after anything that moves the views under a still pointer.
    static func recheck() {
        guard let view = current else { return }
        guard let window = view.window, contains(window.mouseLocationOutsideOfEventStream, in: view) else { return clear() }
    }

    static func clear() {
        current?.endHover()
        current = nil
    }

    static func contains(_ point: NSPoint, in view: NSView) -> Bool {
        view.visibleRect.contains(view.convert(point, from: nil))
    }
}

/// Anything clickable in a menu: hover, press, accessibility. Subclasses only draw, in `applyState`.
@MainActor
class MenuControl: NSView, HoverHighlight {
    private(set) var isHovered = false
    private(set) var isPressed = false
    private var area: NSTrackingArea?
    let isEnabled: Bool
    let onClick: () -> Void

    init(label: String, isEnabled: Bool = true, onClick: @escaping () -> Void) {
        self.isEnabled = isEnabled
        self.onClick = onClick
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerCurve = .continuous
        alphaValue = isEnabled ? 1 : 0.4
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(label)
        setAccessibilityEnabled(isEnabled)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    /// Called inside the right light or dark appearance.
    func applyState() {}

    func refresh() { effectiveAppearance.performAsCurrentDrawingAppearance { applyState() } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let next = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(next)
        area = next
    }

    override func mouseEntered(with event: NSEvent) {
        HoverFocus.enter(self)
        isHovered = isEnabled
        refresh()
    }
    override func mouseExited(with event: NSEvent) { endHover() }
    func endHover() { isHovered = false; isPressed = false; refresh() }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { isPressed = isEnabled; refresh() }
    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        refresh()
        if wasPressed, bounds.insetBy(dx: -4, dy: -4).contains(convert(event.locationInWindow, from: nil)) { onClick() }
    }

    func cancelPress() { isPressed = false; refresh() }

    override func accessibilityPerformPress() -> Bool {
        if isEnabled { onClick() }
        return isEnabled
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); refresh() }

    static func symbol(_ name: String, size: CGFloat, weight: NSFont.Weight = .medium) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: size, weight: weight))
    }

    static func label(_ text: String, _ font: NSFont) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = font
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    func addCentered(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        view.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
    }
}

/// One action per line: icon, plain name, and an arrow when it opens a page.
@MainActor
final class MenuRow: MenuControl {
    enum Kind { case plain, page, checked, destructive }

    private let icon = NSImageView()
    private let title: NSTextField
    private let kind: Kind
    private let mark = NSImageView()

    init(_ text: String, image: NSImage?, kind: Kind = .plain, showsBadge: Bool = false, isEnabled: Bool = true, onClick: @escaping () -> Void) {
        self.kind = kind
        title = Self.label(text, .systemFont(ofSize: 13))
        super.init(label: text, isEnabled: isEnabled, onClick: onClick)
        layer?.cornerRadius = Tokens.Layout.menuRowRadius
        toolTip = text.count > 30 ? text : nil

        icon.image = image
        icon.imageScaling = .scaleProportionallyDown
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        mark.image = kind == .page ? Self.symbol("chevron.right", size: 10.5, weight: .semibold) : Self.symbol("checkmark", size: 11, weight: .semibold)
        mark.isHidden = kind != .page && kind != .checked
        [icon, title, mark].forEach(addCentered)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Tokens.Layout.menuRowHeight),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            icon.widthAnchor.constraint(equalToConstant: 20),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 11),
            title.trailingAnchor.constraint(lessThanOrEqualTo: mark.leadingAnchor, constant: -6),
            mark.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            mark.widthAnchor.constraint(equalToConstant: 14)
        ])
        if showsBadge {
            let badge = UpdateBadge()
            addCentered(badge)
            badge.leadingAnchor.constraint(equalTo: title.trailingAnchor, constant: 7).isActive = true
        }
        if kind == .checked { setAccessibilityValue("activé") }
        refresh()
    }

    convenience init(_ text: String, symbol: String, kind: Kind = .plain, showsBadge: Bool = false, onClick: @escaping () -> Void) {
        self.init(text, image: Self.symbol(symbol, size: 14, weight: .regular), kind: kind, showsBadge: showsBadge, onClick: onClick)
    }

    override func applyState() {
        layer?.backgroundColor = (isHovered ? Tokens.Color.accentActiveSurface : .clear).cgColor
        title.textColor = kind == .destructive ? Tokens.Color.destructiveInk : Tokens.Color.inkPrimary
        icon.contentTintColor = kind == .destructive ? Tokens.Color.destructiveInk : Tokens.Color.inkSecondary
        mark.contentTintColor = kind == .checked ? Tokens.Color.accentActive : Tokens.Color.inkSecondary
    }
}

/// The most usual gestures: a large circle with its name below.
@MainActor
final class MenuRoundButton: MenuControl {
    private let circle = NSView()
    private let icon = NSImageView()
    private let title: NSTextField
    private let isMain: Bool

    init(_ text: String, symbol: String, isMain: Bool = false, onClick: @escaping () -> Void) {
        self.isMain = isMain
        title = Self.label(text, Tokens.Typography.rounded(ofSize: 12, weight: .semibold))
        super.init(label: text, onClick: onClick)
        let side = Tokens.Layout.menuRoundSize
        circle.wantsLayer = true
        circle.layer?.cornerRadius = side / 2
        icon.image = Self.symbol(symbol, size: 18)
        for view in [circle, icon, title] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            view.centerXAnchor.constraint(equalTo: centerXAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            circle.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            circle.widthAnchor.constraint(equalToConstant: side),
            circle.heightAnchor.constraint(equalToConstant: side),
            icon.centerYAnchor.constraint(equalTo: circle.centerYAnchor),
            title.topAnchor.constraint(equalTo: circle.bottomAnchor, constant: 7),
            title.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor),
            title.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4)
        ])
        refresh()
    }

    override func applyState() {
        let rest = isMain ? Tokens.Color.actionFill.withAlphaComponent(isHovered ? 0.86 : 1) : (isHovered ? Tokens.Color.accentActiveSurface : Tokens.Color.glassCardSurface)
        circle.layer?.backgroundColor = rest.cgColor
        circle.alphaValue = isPressed ? 0.75 : 1
        icon.contentTintColor = isMain ? .white : Tokens.Color.inkPrimary
        title.textColor = Tokens.Color.inkPrimary
    }
}

/// Wide button with its shortcut at the end.
@MainActor
final class MenuWideButton: MenuControl {
    private let icon = NSImageView()
    private let title: NSTextField
    private let keys: NSTextField
    private let isMain: Bool

    init(_ text: String, symbol: String, shortcut: String?, tip: String, isMain: Bool = false, isEnabled: Bool = true, onClick: @escaping () -> Void) {
        self.isMain = isMain
        title = Self.label(text, isMain ? Tokens.Typography.rounded(ofSize: 14, weight: .semibold) : .systemFont(ofSize: 13, weight: .medium))
        keys = Self.label(shortcut ?? "", Tokens.Typography.rounded(ofSize: 11.5, weight: .medium))
        super.init(label: tip, isEnabled: isEnabled, onClick: onClick)
        toolTip = tip
        layer?.cornerRadius = isMain ? 16 : 14
        icon.image = Self.symbol(symbol, size: isMain ? 16 : 14)
        // A long shortcut gives way before the name does
        keys.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        [icon, title, keys].forEach(addCentered)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: isMain ? Tokens.Layout.menuMainHeight : Tokens.Layout.menuSecondHeight),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: isMain ? 18 : 13),
            icon.widthAnchor.constraint(equalToConstant: 18),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: isMain ? 11 : 8),
            keys.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 6),
            keys.trailingAnchor.constraint(equalTo: trailingAnchor, constant: isMain ? -18 : -13)
        ])
        refresh()
    }

    override func applyState() {
        layer?.backgroundColor = (isMain
            ? Tokens.Color.actionFill.withAlphaComponent(isPressed ? 0.75 : (isHovered ? 0.88 : 1))
            : (isHovered ? Tokens.Color.accentActiveSurface : Tokens.Color.glassCardSurface)).cgColor
        icon.contentTintColor = isMain ? .white : Tokens.Color.inkPrimary
        title.textColor = isMain ? .white : Tokens.Color.inkPrimary
        keys.textColor = isMain ? NSColor(white: 1, alpha: 0.85) : Tokens.Color.inkSecondary
    }
}

/// Quiet text button: footer, "Effacer", and the way back from a page.
@MainActor
final class MenuTextButton: MenuControl {
    private let icon = NSImageView()
    private let title: NSTextField
    private let isBack: Bool

    init(_ text: String, symbol: String? = nil, height: CGFloat = Tokens.Layout.menuRowHeight, isBack: Bool = false, onClick: @escaping () -> Void) {
        self.isBack = isBack
        title = Self.label(text, isBack ? Tokens.Typography.rounded(ofSize: 15, weight: .semibold) : .systemFont(ofSize: 12.5, weight: .medium))
        super.init(label: isBack ? "Retour, \(text)" : text, onClick: onClick)
        layer?.cornerRadius = Tokens.Layout.menuRowRadius
        icon.image = symbol.flatMap { Self.symbol($0, size: isBack ? 13 : 12.5, weight: isBack ? .semibold : .medium) }
        icon.isHidden = symbol == nil
        let stack = NSStackView(views: [icon, title])
        stack.spacing = 6
        addCentered(stack)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: height),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9)
        ])
        refresh()
    }

    override func applyState() {
        layer?.backgroundColor = (isHovered ? Tokens.Color.accentActiveSurface : .clear).cgColor
        icon.contentTintColor = isBack ? Tokens.Color.accentActive : Tokens.Color.inkSecondary
        title.textColor = isBack || isHovered || !icon.isHidden ? Tokens.Color.inkPrimary : Tokens.Color.inkSecondary
    }
}

/// Quiet separator inside the glass.
@MainActor
final class MenuHairline: NSView {
    private let line = CALayer()
    private let inset: CGFloat

    init(inset: CGFloat = 0, space: CGFloat = 9) {
        self.inset = inset
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.addSublayer(line)
        heightAnchor.constraint(equalToConstant: space * 2 + 1).isActive = true
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
    override func layout() {
        super.layout()
        line.frame = CGRect(x: inset, y: (bounds.height - 1) / 2, width: max(0, bounds.width - inset * 2), height: 1)
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); applyColors() }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance { line.backgroundColor = Tokens.Color.borderTile.cgColor }
    }
}
