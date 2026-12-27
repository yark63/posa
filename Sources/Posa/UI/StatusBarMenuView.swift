import AppKit

/// Content of the menu bar popover: three actions, then every closed shelf as its real pile,
/// straight on the glass with its name below. Built on open, released on close.
@MainActor
final class StatusBarPopoverRootView: NSVisualEffectView {
    private typealias Layout = Tokens.Layout

    private let washLayer = CALayer()
    private let topHighlight = CALayer()
    private let mainStack = NSStackView()
    private(set) var fittedHeight: CGFloat = 320

    init(
        canUndo: Bool,
        pendingUpdate: String? = nil,
        recentShelves: [Shelf],
        newShortcut: String?,
        clipShortcut: String?,
        undoShortcut: String?,
        callbacks: StatusBarPopoverPanel.Callbacks,
        dismiss: @escaping () -> Void
    ) {
        super.init(frame: NSRect(x: 0, y: 0, width: Layout.menuWidth, height: 320))
        material = Tokens.Material.surfaceGlass
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = Layout.menuCornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 1.0
        layer?.insertSublayer(washLayer, at: 0)
        layer?.addSublayer(topHighlight)

        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = Layout.menuGap
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(mainStack)

        let shelves = Array((recentShelves.filter(\.isPinned) + recentShelves.filter { !$0.isPinned }).prefix(Layout.menuMaxShelves))

        let actions = NSStackView(views: [
            MenuActionTile(symbol: "plus", title: "Nouvelle", detail: newShortcut ?? "Étagère", tip: "Ouvre une étagère vide", accented: true) {
                dismiss(); callbacks.onNewShelf()
            },
            MenuActionTile(symbol: "doc.on.clipboard", title: "Coller", detail: clipShortcut ?? "Presse-papiers", tip: "Ouvre une étagère avec le contenu du presse-papiers") {
                dismiss(); callbacks.onClipboard()
            },
            MenuActionTile(symbol: "arrow.uturn.backward", title: "Rouvrir", detail: undoShortcut ?? "La dernière", tip: "Rouvre la dernière étagère fermée", isEnabled: canUndo) {
                dismiss(); callbacks.onReopenLast()
            }
        ])
        actions.orientation = .horizontal
        actions.spacing = Layout.menuGap
        addRow(actions)
        mainStack.setCustomSpacing(Layout.menuSectionGap, after: actions)

        if shelves.isEmpty {
            addRow(Self.emptyHint())
        } else {
            addRow(Self.header(shelves: recentShelves, callbacks: callbacks, dismiss: dismiss))
        }
        let cells = shelves.map { shelf in
            ShelfPebbleCell(
                shelf: shelf,
                onOpen: { dismiss(); callbacks.onReopenRecent(shelf.id) },
                onForget: { dismiss(); callbacks.onForgetRecent(shelf.id) }
            )
        }
        for start in stride(from: 0, to: cells.count, by: Layout.menuColumns) {
            let views: [NSView] = Array(cells[start..<min(start + Layout.menuColumns, cells.count)])
            let row = NSStackView(views: views)
            row.orientation = .horizontal
            row.spacing = Layout.menuGap
            // Previews keep their size: an incomplete row stays aligned to the left
            row.distribution = .fill
            if views.count < Layout.menuColumns { row.addArrangedSubview(Self.spacer()) }
            addRow(row)
            if start > 0 { mainStack.setCustomSpacing(Layout.menuSectionGap, after: mainStack.arrangedSubviews[mainStack.arrangedSubviews.count - 2]) }
        }
        if let pendingUpdate {
            if let last = mainStack.arrangedSubviews.last { mainStack.setCustomSpacing(Layout.menuPadding, after: last) }
            addRow(HairlineView())
            addRow(GlassListRow(symbol: "arrow.down.circle", title: "Installer Posa \(pendingUpdate)") { dismiss(); callbacks.onInstallUpdate() })
        }
        if let last = mainStack.arrangedSubviews.last { mainStack.setCustomSpacing(Layout.menuPadding, after: last) }
        addRow(HairlineView())

        let footer = NSStackView(views: [
            GlassFooterButton(symbol: "gearshape", title: "Réglages", plain: true) { dismiss(); callbacks.onOpenPreferences() },
            GlassFooterButton(symbol: "questionmark.circle", title: "Guide", plain: true) { dismiss(); callbacks.onOpenGuide() },
            Self.spacer(),
            GlassFooterButton(symbol: "power", title: "Quitter", plain: true) { dismiss(); callbacks.onQuit() }
        ])
        footer.orientation = .horizontal
        footer.distribution = .fill
        footer.spacing = 0
        addRow(footer)

        let pad = Layout.menuPadding
        NSLayoutConstraint.activate([
            mainStack.topAnchor.constraint(equalTo: topAnchor, constant: pad),
            mainStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            mainStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad)
        ])

        layoutSubtreeIfNeeded()
        fittedHeight = ceil(mainStack.fittingSize.height) + pad * 2
        applyAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private func addRow(_ view: NSView) {
        mainStack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
    }

    private static func spacer() -> NSView {
        let view = NSView()
        view.setContentHuggingPriority(.init(1), for: .horizontal)
        view.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        return view
    }

    private static func header(
        shelves: [Shelf], callbacks: StatusBarPopoverPanel.Callbacks, dismiss: @escaping () -> Void
    ) -> NSView {
        let title = NSTextField(labelWithString: "Récentes")
        title.font = Tokens.Typography.rounded(ofSize: 13, weight: .semibold)
        title.textColor = Tokens.Color.inkPrimary

        let hasUnpinned = shelves.contains { !$0.isPinned }
        let clear = GlassFooterButton(title: hasUnpinned ? "Effacer" : "Vider épinglées", plain: true) {
            dismiss()
            if hasUnpinned { callbacks.onClearRecent() } else { callbacks.onClearPinned() }
        }
        clear.toolTip = hasUnpinned
            ? "Retire de la liste les étagères non épinglées. Les fichiers ne sont pas touchés."
            : "Retire de la liste les étagères épinglées. Les fichiers ne sont pas touchés."

        let row = NSStackView(views: [title, spacer(), clear])
        row.orientation = .horizontal
        row.distribution = .fill
        row.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 0)
        row.heightAnchor.constraint(equalToConstant: 24).isActive = true
        return row
    }

    private static func emptyHint() -> NSView {
        let title = NSTextField(labelWithString: "Aucune étagère récente")
        title.font = Tokens.Typography.rounded(ofSize: 13, weight: .semibold)
        title.textColor = Tokens.Color.inkPrimary
        let detail = NSTextField(wrappingLabelWithString: "Glisse des fichiers sur l'icône de Posa, en haut de l'écran. Une étagère fermée se retrouve ici.")
        detail.font = Tokens.Typography.rounded(ofSize: 11, weight: .regular)
        detail.textColor = Tokens.Color.inkSecondary
        detail.preferredMaxLayoutWidth = Layout.menuWidth - Layout.menuPadding * 2 - 24
        let stack = NSStackView(views: [title, detail])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 12, bottom: 12, right: 12)
        return stack
    }

    override func layout() {
        super.layout()
        washLayer.frame = bounds
        let sheenW = max(0, bounds.width - Layout.menuCornerRadius * 1.5)
        topHighlight.frame = CGRect(x: (bounds.width - sheenW) / 2, y: bounds.height - 1.5, width: sheenW, height: 1.0)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    private func applyAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            washLayer.backgroundColor = Tokens.Color.glassWash.cgColor
            topHighlight.backgroundColor = Tokens.Color.glassTopHighlight.cgColor
            layer?.borderColor = Tokens.Color.borderGlass.cgColor
        }
    }
}

/// A closed shelf: its pile as in the floating pebble, name and detail below, no box around.
@MainActor
final class ShelfPebbleCell: NSView {
    private typealias Layout = Tokens.Layout

    private let shelf: Shelf
    private let onOpen: () -> Void
    private let onForget: () -> Void

    private let rearCard2 = CALayer()
    private let rearCard1 = CALayer()
    private let front = CALayer()
    private let picture = CALayer()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let metaLabel = NSTextField(labelWithString: "")
    private let badge = NSView()
    private let badgeIcon = NSImageView()

    private var showsPhoto = false
    private var pageSize: CGSize?
    private var isHovered = false
    private var isPressed = false
    private var area: NSTrackingArea?

    init(shelf: Shelf, onOpen: @escaping () -> Void, onForget: @escaping () -> Void) {
        self.shelf = shelf
        self.onOpen = onOpen
        self.onForget = onForget
        super.init(frame: .zero)
        setUp(title: shelf.shortTitle, meta: Self.meta(for: shelf))
        toolTip = shelf.items.prefix(10).map(\.displayName).joined(separator: "\n")
        setAccessibilityLabel("Rouvrir \(shelf.displayTitle)")
        setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: "Retirer de la liste") { onForget(); return true }
        ])
        loadFrontPreview()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    /// "il y a 4 min", with the type or the count in front only when the picture and the name do not already say it.
    static func meta(for shelf: Shelf, now: Date = Date()) -> String {
        let age = shelf.closedAt.map { closed -> String in
            guard now.timeIntervalSince(closed) >= 60 else { return "à l'instant" }
            let formatter = RelativeDateTimeFormatter()
            formatter.locale = Locale(identifier: "fr_FR")
            formatter.unitsStyle = .short
            return formatter.localizedString(for: closed, relativeTo: now)
        }
        let hint: String? = switch shelf.items.count {
        case 1: if case .file = shelf.items[0].kind, !shelf.items[0].isImageFile { shelf.items[0].fileExtensionLabel } else { nil }
        default: shelf.customName != nil ? "\(shelf.items.count)" : nil
        }
        return [hint, age].compactMap { $0 }.joined(separator: " · ")
    }

    private func setUp(title: String, meta: String) {
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        widthAnchor.constraint(equalToConstant: Layout.menuCellWidth).isActive = true
        heightAnchor.constraint(equalToConstant: Layout.menuCellHeight).isActive = true

        for (card, radius) in [(rearCard2, Layout.menuCellRadius - 4), (rearCard1, Layout.menuCellRadius - 2), (front, Layout.menuCellRadius)] {
            card.cornerRadius = radius
            card.cornerCurve = .continuous
            card.borderWidth = 0.75
            card.masksToBounds = true
            layer?.addSublayer(card)
        }
        let count = shelf.items.count
        rearCard1.isHidden = count < 2
        rearCard2.isHidden = count < 3
        picture.masksToBounds = true
        front.addSublayer(picture)

        iconView.imageScaling = .scaleProportionallyDown
        addSubview(iconView)

        titleLabel.stringValue = title
        titleLabel.font = Tokens.Typography.rounded(ofSize: 11, weight: .semibold)
        titleLabel.textColor = Tokens.Color.inkPrimary
        titleLabel.lineBreakMode = .byTruncatingTail
        addSubview(titleLabel)

        metaLabel.stringValue = meta
        metaLabel.font = Tokens.Typography.rounded(ofSize: 10, weight: .regular, tabular: true)
        metaLabel.textColor = Tokens.Color.inkSecondary
        metaLabel.lineBreakMode = .byTruncatingTail
        addSubview(metaLabel)

        badge.wantsLayer = true
        badge.layer?.cornerRadius = Layout.menuBadgeSize / 2
        badgeIcon.contentTintColor = .white
        badge.addSubview(badgeIcon)
        addSubview(badge)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        applyState()
    }

    private static func symbol(_ name: String, size: CGFloat, weight: NSFont.Weight) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: weight))
    }

    private func loadFrontPreview() {
        guard let item = shelf.items.first else { return }
        switch item.kind {
        case .webURL: iconView.image = Self.symbol("globe", size: 24, weight: .regular)
        case .text: iconView.image = Self.symbol("text.alignleft", size: 22, weight: .regular)
        case .file:
            let scale = NSScreen.main?.backingScaleFactor ?? 2
            let size = CGSize(width: Layout.menuCellWidth, height: Layout.menuCellWidth)
            ThumbnailLoader.shared.loadThumbnail(for: item, pointSize: size, scale: scale) { [weak self] image, isPreview in
                guard let self else { return }
                guard isPreview, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                    self.iconView.image = image
                    return
                }
                self.iconView.isHidden = true
                self.showsPhoto = item.isImageFile
                self.pageSize = item.isImageFile ? nil : CGSize(width: cg.width, height: cg.height)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.picture.contents = cg
                self.picture.contentsGravity = item.isImageFile ? .resizeAspectFill : .resizeAspect
                CATransaction.commit()
                self.needsLayout = true
            }
        }
    }

    override func layout() {
        super.layout()
        let previewW = bounds.width
        let count = shelf.items.count
        let peek: CGFloat = count >= 3 ? 8 : (count == 2 ? 4 : 0)
        let bottom = Layout.menuLipHeight
        let frontRect = CGRect(x: 0, y: bottom, width: previewW, height: bounds.height - bottom - peek)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        front.frame = frontRect
        // Pages stay whole on their card, photos fill it
        let page = front.bounds.insetBy(dx: 8, dy: 8)
        picture.frame = showsPhoto ? front.bounds : pageSize.map { PreviewFit.rect(of: $0, in: page) } ?? page
        picture.cornerRadius = pageSize == nil ? 0 : 3
        picture.borderWidth = pageSize == nil ? 0 : 0.5
        // Tall enough (>= 2 x radius) so the corners never clamp into pills
        for (card, inset, lift) in [(rearCard1, previewW * 0.075, 4.0), (rearCard2, previewW * 0.15, 8.0)] {
            card.bounds = CGRect(x: 0, y: 0, width: previewW - inset * 2, height: 34)
            card.position = CGPoint(x: frontRect.midX, y: frontRect.maxY + lift - 17)
        }
        CATransaction.commit()

        iconView.frame = frontRect.insetBy(dx: 16, dy: 12)
        titleLabel.frame = CGRect(x: 2, y: 14, width: previewW - 4, height: 15)
        metaLabel.frame = CGRect(x: 2, y: 0, width: previewW - 4, height: 13)

        let side = Layout.menuBadgeSize
        badge.frame = CGRect(x: frontRect.maxX - side - 6, y: frontRect.maxY - side - 6, width: side, height: side)
        badgeIcon.frame = badge.bounds
    }

    // MARK: Interaction

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let next = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(next)
        area = next
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true; applyState() }
    override func mouseExited(with event: NSEvent) { isHovered = false; isPressed = false; applyState() }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        isPressed = !isOnForget(event)
        applyState()
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        applyState()
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        if isOnForget(event) {
            // Pressed on the photo and released on the cross: neither opens nor forgets
            if !wasPressed { onForget() }
        } else if wasPressed {
            onOpen()
        }
    }

    private func isOnForget(_ event: NSEvent) -> Bool {
        guard isHovered else { return false }
        return badge.frame.insetBy(dx: -4, dy: -4).contains(convert(event.locationInWindow, from: nil))
    }

    override func accessibilityPerformPress() -> Bool { onOpen(); return true }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); applyState() }

    /// At rest: a pin on pinned shelves. Under the pointer: the pile opens slightly and the cross takes the pin's place.
    private func applyState() {
        let isPinned = shelf.isPinned
        let showsForget = isHovered
        badge.isHidden = !(isPinned || showsForget)
        badgeIcon.image = Self.symbol(showsForget ? "xmark" : "pin.fill", size: 8.5, weight: .bold)

        CATransaction.begin()
        CATransaction.setAnimationDuration(Tokens.Motion.effectiveResponseDuration)
        CATransaction.setDisableActions(Tokens.Motion.reduceMotion)
        rearCard1.transform = CATransform3DMakeTranslation(0, isHovered ? 1 : 0, 0)
        rearCard2.transform = CATransform3DMakeTranslation(0, isHovered ? 2 : 0, 0)
        front.opacity = isPressed ? 0.78 : 1

        effectiveAppearance.performAsCurrentDrawingAppearance {
            let accent = Tokens.Color.accentActive
            // A white page stays visible on its white card
            picture.borderColor = Tokens.Color.borderTile.cgColor
            rearCard2.backgroundColor = Tokens.Color.stackRearCardSecondary.cgColor
            rearCard2.borderColor = Tokens.Color.borderGlass.cgColor
            rearCard1.backgroundColor = Tokens.Color.stackRearCardPrimary.cgColor
            rearCard1.borderColor = Tokens.Color.stackCardBorder.cgColor

            front.backgroundColor = Tokens.Color.frontCardSurface.cgColor
            iconView.contentTintColor = Tokens.Color.inkSecondary
            // The color of the shelf rings its picture; the pointer rings it in cobalt
            let ring = isHovered ? accent : shelf.color.map(Tokens.shelfTint)
            front.borderColor = (ring ?? Tokens.Color.stackCardBorder).cgColor
            front.borderWidth = ring == nil ? 0.75 : 2
            badge.layer?.backgroundColor = (showsForget ? NSColor(white: 0, alpha: 0.62) : accent).cgColor
        }
        CATransaction.commit()
    }
}

/// One of the three actions on top of the menu; the first one, in cobalt, is the usual one.
@MainActor
final class MenuActionTile: NSView {
    private typealias Layout = Tokens.Layout

    private let accented: Bool
    private let isEnabled: Bool
    private let onClick: () -> Void
    private let icon = NSImageView()
    private let titleLabel: NSTextField
    private let detailLabel: NSTextField
    private var isHovered = false
    private var isPressed = false
    private var area: NSTrackingArea?

    init(symbol: String, title: String, detail: String, tip: String, accented: Bool = false, isEnabled: Bool = true, onClick: @escaping () -> Void) {
        self.accented = accented
        self.isEnabled = isEnabled
        self.onClick = onClick
        titleLabel = NSTextField(labelWithString: title)
        detailLabel = NSTextField(labelWithString: detail)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        toolTip = tip
        wantsLayer = true
        layer?.cornerRadius = Layout.menuCellRadius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = accented ? 0 : 1
        alphaValue = isEnabled ? 1 : 0.4

        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
        titleLabel.font = Tokens.Typography.rounded(ofSize: 12, weight: .semibold)
        detailLabel.font = Tokens.Typography.rounded(ofSize: 10, weight: .regular)
        for label in [titleLabel, detailLabel] { label.alignment = .center; label.lineBreakMode = .byTruncatingTail }
        [icon, titleLabel, detailLabel].forEach(addSubview)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Layout.menuCellWidth),
            heightAnchor.constraint(equalToConstant: Layout.menuActionHeight)
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(tip)
        setAccessibilityEnabled(isEnabled)
        applyState()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func layout() {
        super.layout()
        icon.frame = CGRect(x: 0, y: 40, width: bounds.width, height: 22)
        titleLabel.frame = CGRect(x: 4, y: 22, width: bounds.width - 8, height: 16)
        detailLabel.frame = CGRect(x: 4, y: 9, width: bounds.width - 8, height: 13)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let next = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(next)
        area = next
    }

    override func mouseEntered(with event: NSEvent) { isHovered = isEnabled; applyState() }
    override func mouseExited(with event: NSEvent) { isHovered = false; isPressed = false; applyState() }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { isPressed = isEnabled; applyState() }
    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        applyState()
        if wasPressed, bounds.contains(convert(event.locationInWindow, from: nil)) { onClick() }
    }

    override func accessibilityPerformPress() -> Bool {
        if isEnabled { onClick() }
        return isEnabled
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); applyState() }

    private func applyState() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if accented {
                layer?.backgroundColor = Tokens.Color.actionFill.withAlphaComponent(isPressed ? 0.75 : (isHovered ? 0.88 : 1)).cgColor
            } else {
                layer?.backgroundColor = (isHovered ? Tokens.Color.accentActiveSurface : Tokens.Color.glassCardSurface).cgColor
                layer?.borderColor = (isHovered ? Tokens.Color.accentActive.withAlphaComponent(0.35) : Tokens.Color.glassCardBorder).cgColor
            }
            icon.contentTintColor = accented ? .white : Tokens.Color.inkPrimary
            titleLabel.textColor = accented ? .white : Tokens.Color.inkPrimary
            detailLabel.textColor = accented ? NSColor(white: 1, alpha: 0.85) : Tokens.Color.inkSecondary
        }
    }
}

/// Quiet separator inside the glass.
@MainActor
private final class HairlineView: NSView {
    init() {
        super.init(frame: .zero)
        wantsLayer = true
        heightAnchor.constraint(equalToConstant: 1).isActive = true
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); applyColors() }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Tokens.Color.borderTile.cgColor
        }
    }
}
