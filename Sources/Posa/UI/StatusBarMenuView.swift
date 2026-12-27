import AppKit

/// Content of the menu bar popover: one large button, two smaller ones, then the closed shelves as small pockets.
/// Built on open, released on close.
@MainActor
final class StatusBarPopoverRootView: PocketGlassView {
    private typealias Layout = Tokens.Layout

    private var last: NSView?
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
        setCorners(top: Layout.menuCornerRadius, bottom: Layout.menuCornerRadius)
        applyGlass(color: nil, isLit: false)
        func leaving(_ action: @escaping () -> Void) -> () -> Void { { dismiss(); action() } }

        add(MenuWideButton(
            "Nouvelle étagère", symbol: "plus", shortcut: newShortcut, tip: "Ouvre une étagère vide", isMain: true, onClick: leaving(callbacks.onNewShelf)
        ), gap: Layout.menuPadding)
        let two = NSStackView(views: [
            MenuWideButton("Coller", symbol: "doc.on.clipboard", shortcut: clipShortcut, tip: "Ouvre une étagère avec le contenu du presse-papiers", onClick: leaving(callbacks.onClipboard)),
            MenuWideButton("Rouvrir", symbol: "arrow.uturn.backward", shortcut: undoShortcut, tip: "Rouvre la dernière étagère fermée", isEnabled: canUndo, onClick: leaving(callbacks.onReopenLast))
        ])
        two.distribution = .fillEqually
        two.spacing = Layout.menuGap
        add(two, gap: Layout.menuGap)

        let shelves = (recentShelves.filter(\.isPinned) + recentShelves.filter { !$0.isPinned }).prefix(Layout.menuMaxShelves)
        if shelves.isEmpty {
            add(Self.emptyHint(), gap: Layout.menuSectionGap)
        } else {
            add(Self.header(shelves: recentShelves, callbacks: callbacks, leaving: leaving), gap: Layout.menuSectionGap)
        }
        let cells = shelves.map { shelf in
            ShelfPocketCell(
                shelf: shelf,
                onOpen: leaving { callbacks.onReopenRecent(shelf.id) },
                onForget: leaving { callbacks.onForgetRecent(shelf.id) }
            )
        }
        for start in stride(from: 0, to: cells.count, by: Layout.menuColumns) {
            var views: [NSView] = Array(cells[start..<min(start + Layout.menuColumns, cells.count)])
            // Pockets keep their size: an incomplete line stays aligned to the left
            if views.count < Layout.menuColumns { views.append(Self.spacer()) }
            let line = NSStackView(views: views)
            line.distribution = .fill
            line.spacing = Layout.menuColumnGap
            add(line, gap: start == 0 ? 6 : Layout.menuLineGap)
        }

        add(MenuHairline(space: 0), gap: Layout.menuSectionGap, outset: Layout.menuRowOutset)
        if let pendingUpdate {
            add(MenuRow("Installer Posa \(pendingUpdate)", symbol: "arrow.down.circle", showsBadge: true, onClick: leaving(callbacks.onInstallUpdate)), gap: Layout.menuGap, outset: Layout.menuRowOutset)
        }
        let footer = NSStackView(views: [
            MenuTextButton("Réglages", symbol: "gearshape", onClick: leaving(callbacks.onOpenPreferences)),
            MenuTextButton("Guide", symbol: "questionmark.circle", onClick: leaving(callbacks.onOpenGuide)),
            Self.spacer(),
            MenuTextButton("Quitter", symbol: "power", onClick: leaving(callbacks.onQuit))
        ])
        footer.distribution = .fill
        footer.spacing = 0
        add(footer, gap: pendingUpdate == nil ? Layout.menuGap : 2, outset: Layout.menuRowOutset)

        layoutSubtreeIfNeeded()
        fittedHeight = ceil(bounds.height - footer.frame.minY) + Layout.menuPadding - Layout.menuRowOutset
    }

    /// Next line of the menu, `gap` below the previous one.
    private func add(_ view: NSView, gap: CGFloat, outset: CGFloat = 0) {
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: last?.bottomAnchor ?? topAnchor, constant: gap),
            view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Layout.menuPadding - outset),
            view.trailingAnchor.constraint(equalTo: trailingAnchor, constant: outset - Layout.menuPadding)
        ])
        last = view
    }

    private static func spacer() -> NSView {
        let view = NSView()
        view.setContentHuggingPriority(.init(1), for: .horizontal)
        view.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        return view
    }

    private static func header(
        shelves: [Shelf], callbacks: StatusBarPopoverPanel.Callbacks, leaving: (@escaping () -> Void) -> () -> Void
    ) -> NSView {
        let title = MenuControl.label("Récentes", Tokens.Typography.rounded(ofSize: 13, weight: .semibold))
        title.textColor = Tokens.Color.inkPrimary
        let hasUnpinned = shelves.contains { !$0.isPinned }
        let clear = MenuTextButton(
            hasUnpinned ? "Effacer" : "Vider épinglées", height: 28, onClick: leaving(hasUnpinned ? callbacks.onClearRecent : callbacks.onClearPinned)
        )
        clear.toolTip = hasUnpinned
            ? "Retire de la liste les étagères non épinglées. Les fichiers ne sont pas touchés."
            : "Retire de la liste les étagères épinglées. Les fichiers ne sont pas touchés."
        let row = NSStackView(views: [title, spacer(), clear])
        row.distribution = .fill
        row.edgeInsets = NSEdgeInsets(top: 0, left: 2, bottom: 0, right: 0)
        return row
    }

    private static func emptyHint() -> NSView {
        let title = MenuControl.label("Aucune étagère récente", Tokens.Typography.rounded(ofSize: 13, weight: .semibold))
        title.textColor = Tokens.Color.inkPrimary
        let detail = NSTextField(wrappingLabelWithString: "Glisse des fichiers sur l'icône de Posa, en haut de l'écran. Une étagère fermée se retrouve ici.")
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = Tokens.Color.inkSecondary
        detail.preferredMaxLayoutWidth = Layout.menuWidth - Layout.menuPadding * 2 - 4
        let stack = NSStackView(views: [title, detail])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 2, bottom: 0, right: 2)
        return stack
    }
}

/// A closed shelf as a small pocket: its first files stick out, its name and age are on the front.
@MainActor
final class ShelfPocketCell: MenuControl {
    private typealias Layout = Tokens.Layout

    /// Distance from the center of the pocket, from its top, and tilt in degrees, front file first.
    private static let fans: [[(x: CGFloat, top: CGFloat, angle: CGFloat)]] = [
        [(0, 4, -4)],
        [(7, 4, 4), (-9, 9, -10)],
        [(0, 4, 3), (-14, 11, -12), (15, 12, 14)]
    ]

    private let shelf: Shelf
    private let onForget: () -> Void
    private let back = CAShapeLayer()
    private let front = CAShapeLayer()
    private var cards: [MiniCard] = []
    private let titleLabel: NSTextField
    private let metaLabel: NSTextField
    private let cross = NSView()
    private let crossIcon = NSImageView()

    init(shelf: Shelf, onOpen: @escaping () -> Void, onForget: @escaping () -> Void) {
        self.shelf = shelf
        self.onForget = onForget
        titleLabel = Self.label(shelf.shortTitle, Tokens.Typography.rounded(ofSize: 11.5, weight: .semibold))
        metaLabel = Self.label(shelf.isPinned ? "Épinglée" : Self.age(of: shelf), Tokens.Typography.rounded(ofSize: 10, weight: shelf.isPinned ? .semibold : .regular, tabular: true))
        super.init(label: "Rouvrir \(shelf.displayTitle)", onClick: onOpen)
        setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: "Retirer de la liste") { onForget(); return true }
        ])
        // The front is narrow: the whole name is always here
        toolTip = ([shelf.displayTitle, Self.meta(for: shelf)] + (shelf.items.count > 1 ? shelf.items.prefix(10).map { "• \($0.displayName)" } : []))
            .filter { !$0.isEmpty }.joined(separator: "\n")
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Layout.menuCellWidth),
            heightAnchor.constraint(equalToConstant: Layout.menuCellHeight)
        ])

        let scale = NSScreen.main?.backingScaleFactor ?? 2
        layer?.addSublayer(back)
        cards = shelf.items.prefix(3).map { MiniCard(item: $0, scale: scale) }
        cards.reversed().forEach { layer?.addSublayer($0.layer) }
        front.shadowColor = .black
        front.shadowRadius = 4
        front.shadowOffset = CGSize(width: 0, height: -1)
        layer?.addSublayer(front)

        for label in [titleLabel, metaLabel] {
            label.translatesAutoresizingMaskIntoConstraints = true
            addSubview(label)
        }
        cross.wantsLayer = true
        cross.layer?.cornerRadius = Layout.menuBadgeSize / 2
        crossIcon.image = Self.symbol("xmark", size: 8.5, weight: .bold)
        crossIcon.contentTintColor = .white
        cross.addSubview(crossIcon)
        addSubview(cross)
        refresh()
    }

    static func age(of shelf: Shelf, now: Date = Date()) -> String {
        guard let closed = shelf.closedAt else { return "" }
        guard now.timeIntervalSince(closed) >= 60 else { return "à l'instant" }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.unitsStyle = .short
        return formatter.localizedString(for: closed, relativeTo: now)
    }

    /// Age, with the type or the count in front only when the name does not already say it.
    static func meta(for shelf: Shelf, now: Date = Date()) -> String {
        let hint: String? = switch shelf.items.count {
        case 1: if case .file = shelf.items[0].kind, !shelf.items[0].isImageFile { shelf.items[0].fileExtensionLabel } else { nil }
        default: shelf.customName != nil ? "\(shelf.items.count)" : nil
        }
        return [hint, age(of: shelf, now: now)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let backRect = CGRect(x: 0, y: Layout.menuPocketBackBottom, width: bounds.width, height: Layout.menuPocketBackHeight)
        let frontRect = CGRect(x: 0, y: 0, width: bounds.width, height: Layout.menuPocketFrontHeight)
        back.path = PocketShape.path(in: backRect.insetBy(dx: 0.75, dy: 0.75), top: Layout.menuPocketBackRadius, bottom: Layout.menuPocketBackRadius)
        front.path = PocketShape.path(in: frontRect.insetBy(dx: 0.75, dy: 0.75), top: Layout.menuPocketTopRadius, bottom: Layout.menuPocketBottomRadius)
        front.shadowPath = front.path
        CATransaction.commit()
        placeCards()
        titleLabel.frame = CGRect(x: 7, y: 25, width: bounds.width - 14, height: 16)
        metaLabel.frame = CGRect(x: 7, y: 10, width: bounds.width - 14, height: 14)
        let side = Layout.menuBadgeSize
        cross.frame = CGRect(x: bounds.maxX - side, y: bounds.maxY - side - 2, width: side, height: side)
        crossIcon.frame = cross.bounds
    }

    private func placeCards() {
        guard !cards.isEmpty else { return }
        for (card, place) in zip(cards, Self.fans[cards.count - 1]) {
            card.layer.position = CGPoint(
                x: bounds.midX + place.x,
                y: bounds.maxY - place.top - Layout.menuCardHeight / 2 + (isHovered ? Layout.menuCardLift : 0)
            )
            card.layer.transform = CATransform3DMakeRotation(-place.angle * .pi / 180, 0, 0, 1)
        }
    }

    // MARK: Interaction

    override func mouseDown(with event: NSEvent) {
        if !isOnCross(event) { super.mouseDown(with: event) }
    }

    override func mouseUp(with event: NSEvent) {
        guard isOnCross(event) else { return super.mouseUp(with: event) }
        // Pressed on the pocket and released on the cross: neither opens nor forgets
        if isPressed { cancelPress() } else { onForget() }
    }

    private func isOnCross(_ event: NSEvent) -> Bool {
        isHovered && cross.frame.insetBy(dx: -3, dy: -3).contains(convert(event.locationInWindow, from: nil))
    }

    /// Under the pointer the files rise a little and the cross appears.
    override func applyState() {
        cross.isHidden = !isHovered
        CATransaction.begin()
        CATransaction.setAnimationDuration(Tokens.Motion.effectiveResponseDuration)
        CATransaction.setDisableActions(Tokens.Motion.reduceMotion)
        if bounds.width > 0 { placeCards() }
        layer?.opacity = isPressed ? 0.78 : 1
        let dark = effectiveAppearance.isDark
        // The color of the shelf rings its pocket
        let rim = (shelf.color.map(Tokens.shelfTint) ?? Tokens.Color.borderGlass).cgColor
        for (shape, fill) in [(back, Tokens.Color.glassCardSurface), (front, Tokens.Color.menuPocketFront)] {
            shape.fillColor = fill.cgColor
            shape.strokeColor = rim
            shape.lineWidth = shelf.color == nil ? 1 : 1.5
        }
        front.shadowOpacity = dark ? 0.35 : 0.14
        cards.forEach { $0.applyColors(dark: dark) }
        cross.layer?.backgroundColor = NSColor(white: 0, alpha: 0.62).cgColor
        titleLabel.textColor = Tokens.Color.inkPrimary
        metaLabel.textColor = shelf.isPinned ? Tokens.Color.accentActive : Tokens.Color.inkSecondary
        CATransaction.commit()
    }
}

/// One file sticking out of a small pocket. Plain layers: AppKit straightens the tilt of a view's own layer.
@MainActor
private final class MiniCard {
    private typealias Layout = Tokens.Layout

    let layer = CALayer()
    private let clip = CALayer()
    private let picture = CALayer()
    private let item: ShelfItem
    private var iconName: String?

    init(item: ShelfItem, scale: CGFloat) {
        self.item = item
        let size = CGSize(width: Layout.menuCardWidth, height: Layout.menuCardHeight)
        let bounds = CGRect(origin: .zero, size: size)
        layer.bounds = bounds
        layer.shadowColor = .black
        layer.shadowRadius = 3
        layer.shadowOffset = CGSize(width: 0, height: -2)
        layer.shadowPath = CGPath(roundedRect: bounds, cornerWidth: Layout.menuCardRadius, cornerHeight: Layout.menuCardRadius, transform: nil)
        clip.frame = bounds
        clip.cornerRadius = Layout.menuCardRadius
        clip.cornerCurve = .continuous
        clip.masksToBounds = true
        clip.shouldRasterize = true
        clip.rasterizationScale = scale
        layer.addSublayer(clip)
        // Icons sit in the part above the pocket
        picture.frame = CGRect(x: (size.width - 26) / 2, y: size.height - 38, width: 26, height: 26)
        picture.contentsGravity = .resizeAspect
        picture.contentsScale = scale
        picture.masksToBounds = true
        clip.addSublayer(picture)

        switch item.kind {
        case .webURL: iconName = "globe"
        case .text: iconName = "text.alignleft"
        case .file:
            ThumbnailLoader.shared.loadThumbnail(for: item, pointSize: size, scale: scale) { [weak self] in self?.show($0, isPreview: $1) }
        }
    }

    private func show(_ image: NSImage, isPreview: Bool) {
        var wanted = CGRect(origin: .zero, size: isPreview ? clip.bounds.size : picture.bounds.size)
        guard let bitmap = image.cgImage(forProposedRect: &wanted, context: nil, hints: nil) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.contents = bitmap
        if isPreview {
            picture.frame = clip.bounds
            picture.contentsGravity = .resizeAspectFill
        }
        CATransaction.commit()
    }

    func applyColors(dark: Bool) {
        clip.backgroundColor = Tokens.Color.frontCardSurface.cgColor
        clip.borderWidth = item.isImageFile ? Layout.menuCardEdge : 0.75
        clip.borderColor = (item.isImageFile ? Tokens.Color.pocketCardEdge : Tokens.Color.stackCardBorder).cgColor
        layer.shadowOpacity = dark ? 0.45 : 0.22
        if let iconName {
            // A layer draws its image later, outside the current appearance: the color is settled now
            let ink = NSColor(cgColor: Tokens.Color.inkSecondary.cgColor) ?? .gray
            let config = NSImage.SymbolConfiguration(pointSize: 18, weight: .regular).applying(.init(paletteColors: [ink]))
            picture.contents = NSImage(systemSymbolName: iconName, accessibilityDescription: nil)?.withSymbolConfiguration(config)
            picture.contentsGravity = .center
        }
    }
}
