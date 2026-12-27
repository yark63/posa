import AppKit

// Pieces of the settings window, in the language of the two menus: round buttons, bare lines on the glass.

/// A menu control that the keyboard also reaches, when macOS keyboard navigation is on.
@MainActor
class SettingsControl: MenuControl {
    var focusRadius: CGFloat { layer?.cornerRadius ?? 0 }
    var focusRect: NSRect { bounds }

    override var acceptsFirstResponder: Bool { isEnabled && NSApp?.isFullKeyboardAccessEnabled == true }
    override var canBecomeKeyView: Bool { acceptsFirstResponder && !isHiddenOrHasHiddenAncestor }
    override var focusRingMaskBounds: NSRect { focusRect }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: focusRect, xRadius: focusRadius, yRadius: focusRadius).fill() }

    override func keyDown(with event: NSEvent) {
        if [" ", "\r"].contains(event.charactersIgnoringModifiers) { onClick() } else { super.keyDown(with: event) }
    }
}

/// One page of the settings: a circle with its name below, filled with cobalt when open.
@MainActor
final class SettingsTabButton: SettingsControl {
    private let circle = NSView()
    private let icon = NSImageView()
    private let title: NSTextField
    private let name: String
    private let badge = UpdateBadge()

    var isSelected = false {
        didSet {
            setAccessibilityValue(isSelected ? "ouvert" : nil)
            refresh()
        }
    }
    var showsBadge = false {
        didSet {
            badge.isHidden = !showsBadge
            setAccessibilityLabel(showsBadge ? "\(name), version disponible" : name)
        }
    }

    init(_ name: String, symbol: String, onClick: @escaping () -> Void) {
        self.name = name
        title = Self.label(name, Tokens.Typography.textSettingsTab)
        super.init(label: name, onClick: onClick)
        let side = Tokens.Layout.settingsTabSize
        circle.wantsLayer = true
        circle.layer?.cornerRadius = side / 2
        icon.image = Self.symbol(symbol, size: 16)
        badge.isHidden = true
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for view in [circle, icon, title] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            view.centerXAnchor.constraint(equalTo: centerXAnchor).isActive = true
        }
        addSubview(badge)
        NSLayoutConstraint.activate([
            circle.topAnchor.constraint(equalTo: topAnchor),
            circle.widthAnchor.constraint(equalToConstant: side),
            circle.heightAnchor.constraint(equalToConstant: side),
            icon.centerYAnchor.constraint(equalTo: circle.centerYAnchor),
            title.topAnchor.constraint(equalTo: circle.bottomAnchor, constant: 6),
            title.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor),
            title.bottomAnchor.constraint(equalTo: bottomAnchor),
            badge.centerXAnchor.constraint(equalTo: circle.trailingAnchor, constant: -6),
            badge.centerYAnchor.constraint(equalTo: circle.topAnchor, constant: 6)
        ])
        refresh()
    }

    override var focusRect: NSRect { circle.frame }
    override var focusRadius: CGFloat { Tokens.Layout.settingsTabSize / 2 }

    override func applyState() {
        circle.layer?.backgroundColor = (isSelected
            ? Tokens.Color.actionFill
            : (isHovered ? Tokens.Color.accentActiveSurface : Tokens.Color.glassCardSurface)).cgColor
        circle.alphaValue = isPressed ? 0.75 : 1
        icon.contentTintColor = isSelected ? .white : Tokens.Color.inkPrimary
        title.textColor = Tokens.Color.inkPrimary
    }
}

/// `×` of the window: small circle, larger clickable square.
@MainActor
final class SettingsCloseButton: SettingsControl {
    private let circle = CALayer()
    private let icon = NSImageView()

    init(onClick: @escaping () -> Void) {
        super.init(label: "Fermer les réglages", onClick: onClick)
        toolTip = "Fermer"
        layer?.addSublayer(circle)
        icon.image = Self.symbol("xmark", size: 10, weight: .semibold)
        addCentered(icon)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Tokens.Layout.closeButtonHitSize),
            heightAnchor.constraint(equalToConstant: Tokens.Layout.closeButtonHitSize),
            icon.centerXAnchor.constraint(equalTo: centerXAnchor)
        ])
        refresh()
    }

    override var focusRect: NSRect {
        let side = Tokens.Layout.settingsCloseSize
        return NSRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
    }
    override var focusRadius: CGFloat { Tokens.Layout.settingsCloseSize / 2 }

    override func layout() {
        super.layout()
        circle.frame = focusRect
        circle.cornerRadius = focusRadius
    }

    override func applyState() {
        circle.backgroundColor = (isHovered ? Tokens.Color.closeButtonHover : Tokens.Color.glassCardSurface).cgColor
        icon.contentTintColor = Tokens.Color.inkPrimary
    }
}

/// Button of a page. With `menu`, the click opens it just below.
@MainActor
final class SettingsButton: SettingsControl {
    private let icon = NSImageView()
    private let title: NSTextField
    private let isMain: Bool

    init(_ text: String, symbol: String, isMain: Bool = false, onClick: @escaping () -> Void) {
        self.isMain = isMain
        title = Self.label(text, .systemFont(ofSize: 13, weight: .medium))
        super.init(label: text, onClick: onClick)
        layer?.cornerRadius = 12
        icon.image = Self.symbol(symbol, size: 12.5)
        let stack = NSStackView(views: [icon, title])
        stack.spacing = 8
        addCentered(stack)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Tokens.Layout.menuRowHeight),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14)
        ])
        refresh()
    }

    convenience init(_ text: String, symbol: String, menu: NSMenu) {
        weak var button: SettingsButton?
        self.init(text, symbol: symbol) {
            guard let button else { return }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: button)
            HoverFocus.recheck()
        }
        button = self
        setAccessibilityRole(.popUpButton)
    }

    override func applyState() {
        layer?.backgroundColor = (isMain
            ? Tokens.Color.actionFill.withAlphaComponent(isPressed ? 0.75 : (isHovered ? 0.88 : 1))
            : (isHovered ? Tokens.Color.accentActiveSurface : Tokens.Color.glassCardSurface)).cgColor
        icon.contentTintColor = isMain ? .white : Tokens.Color.inkSecondary
        title.textColor = isMain ? .white : Tokens.Color.inkPrimary
    }
}

/// One setting per line: icon, plain name, control on the right. The whole line answers the click.
@MainActor
final class SettingsLine: NSView, HoverHighlight {
    private let icon = NSImageView()
    private let onClick: (() -> Void)?
    private(set) var isHovered = false
    private var area: NSTrackingArea?

    /// `onClick`: what the line does outside of its control. `nil` leaves it inert, without a hover.
    init(_ text: String, image: NSImage?, detail: String = "", trailing: [NSView], isEnabled: Bool = true, onClick: (() -> Void)? = nil) {
        self.onClick = isEnabled ? onClick : nil
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = Tokens.Layout.menuRowRadius
        layer?.cornerCurve = .continuous
        alphaValue = isEnabled ? 1 : 0.4

        icon.image = image
        icon.imageScaling = .scaleProportionallyDown
        icon.contentTintColor = Tokens.Color.inkSecondary
        let title = MenuControl.label(text, .systemFont(ofSize: 13))
        title.textColor = Tokens.Color.inkPrimary
        title.lineBreakMode = .byTruncatingMiddle
        title.toolTip = text.count > 40 ? text : nil
        let info = MenuControl.label(detail, .systemFont(ofSize: 11.5))
        info.textColor = Tokens.Color.inkSecondary
        info.isHidden = detail.isEmpty
        for (label, priority) in [(title, 300), (info, 260)] {
            label.setContentCompressionResistancePriority(.init(Float(priority)), for: .horizontal)
        }
        let controls = NSStackView(views: trailing)
        controls.spacing = trailing.first is SettingsPopup ? 0 : 8
        let words = NSStackView(views: [title, info])
        words.spacing = 8
        words.alignment = .firstBaseline
        for view in [icon, words, controls] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            view.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Tokens.Layout.settingsRowHeight),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            icon.widthAnchor.constraint(equalToConstant: 20),
            icon.heightAnchor.constraint(equalToConstant: 20),
            words.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 11),
            words.trailingAnchor.constraint(lessThanOrEqualTo: controls.leadingAnchor, constant: -12),
            controls.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10)
        ])
    }

    convenience init(_ text: String, symbol: String, trailing: [NSView], isEnabled: Bool = true, onClick: (() -> Void)? = nil) {
        self.init(text, image: MenuControl.symbol(symbol, size: 14, weight: .regular), trailing: trailing, isEnabled: isEnabled, onClick: onClick)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let next = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(next)
        area = next
    }

    override func mouseEntered(with event: NSEvent) {
        HoverFocus.enter(self)
        isHovered = onClick != nil
        applyColor()
    }
    override func mouseExited(with event: NSEvent) { endHover() }
    func endHover() { isHovered = false; applyColor() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); applyColor() }
    /// Never moves the window from here, even on an inert line.
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
        // The click may have opened a list, closed elsewhere
        HoverFocus.recheck()
    }

    private func applyColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (isHovered ? Tokens.Color.accentActiveSurface : .clear).cgColor
        }
    }
}

/// Native switch that reports its new state.
@MainActor
final class SettingsSwitch: NSSwitch {
    private var onChange: (Bool) -> Void = { _ in }

    convenience init(label: String, isOn: Bool, onChange: @escaping (Bool) -> Void) {
        self.init(frame: .zero)
        self.onChange = onChange
        controlSize = .small
        state = isOn ? .on : .off
        target = self
        action = #selector(changed)
        setAccessibilityLabel(label)
    }

    @objc private func changed() { onChange(state == .on) }
}

/// Darker ground under a switch: on light glass, the native track of a switch that is off can hardly be seen.
@MainActor
final class SettingsSwitchTrack: NSView {
    init(_ control: SettingsSwitch) {
        super.init(frame: .zero)
        wantsLayer = true
        control.translatesAutoresizingMaskIntoConstraints = false
        addSubview(control)
        NSLayoutConstraint.activate([
            control.topAnchor.constraint(equalTo: topAnchor), control.bottomAnchor.constraint(equalTo: bottomAnchor),
            control.leadingAnchor.constraint(equalTo: leadingAnchor), control.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
        applyColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
    override func layout() { super.layout(); layer?.cornerRadius = bounds.height / 2 }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); applyColor() }

    private func applyColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = Tokens.Color.switchTrack.cgColor }
    }
}

/// Native pop-up without its grey box: the current choice in quiet ink, then the two arrows.
@MainActor
final class SettingsPopup: NSPopUpButton {
    private var onPick: (Int) -> Void = { _ in }

    convenience init(label: String, titles: [String], selected: Int, onPick: @escaping (Int) -> Void) {
        self.init(frame: .zero, pullsDown: false)
        self.onPick = onPick
        isBordered = false
        font = .systemFont(ofSize: 12.5)
        contentTintColor = Tokens.Color.inkSecondary
        (cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        // Built item by item: `addItems(withTitles:)` would drop duplicate names
        titles.forEach { menu?.addItem(NSMenuItem(title: $0, action: nil, keyEquivalent: "")) }
        selectItem(at: selected)
        target = self
        action = #selector(picked)
        setAccessibilityLabel(label)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.init(700), for: .horizontal)
        widthAnchor.constraint(lessThanOrEqualToConstant: 250).isActive = true
    }

    /// As wide as the current choice, not as the longest one, so that it stays against the arrows.
    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        guard let font, let title = titleOfSelectedItem else { return size }
        return NSSize(width: ceil((title as NSString).size(withAttributes: [.font: font]).width) + 12, height: size.height)
    }

    /// Returns once the list is closed, maybe far from this line.
    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        HoverFocus.recheck()
    }

    @objc private func picked() {
        invalidateIntrinsicContentSize()
        onPick(indexOfSelectedItem)
    }
}
