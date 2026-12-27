import AppKit
import Foundation

/// Liquid Glass Tactile Action Palette ("Option 1 · Palette Tactile") anchored beside a floating pebble.
/// Created on demand and released completely on close (0 MB idle RAM, 0% idle CPU).
@MainActor
final class ShelfActionPalettePanel: NSPanel {
    struct Callbacks {
        var onPerformAction: (FileAction) -> Void
        var onQuickLook: () -> Void
        var onCopy: () -> Void
        var onCopyPaths: () -> Void
        var onCopyToFolder: () -> Void
        var onPaste: () -> Void
        var onToggleMoveMode: (Bool) -> Void
        var onSetColor: (ShelfColor?) -> Void
        var onTogglePin: () -> Void
        var onDock: () -> Void
        var onClearOrClose: () -> Void
        var onOpenNativeMenu: (NSView, NSPoint) -> Void
        var onOpenImagesMenu: ((NSView, NSPoint) -> Void)?
        var onOpenPreferences: () -> Void
    }

    private let paletteWidth: CGFloat = 286
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?
    private var onDismiss: (() -> Void)?

    init(
        shelf: Shelf,
        items: [ShelfItem],
        movesOnDragOut: Bool,
        anchorCardRect: NSRect,
        callbacks: Callbacks,
        onDismiss: @escaping () -> Void
    ) {
        self.onDismiss = onDismiss
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: paletteWidth, height: 340),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false

        let content = PaletteRootView(
            width: paletteWidth,
            shelf: shelf,
            items: items,
            movesOnDragOut: movesOnDragOut,
            callbacks: callbacks,
            dismiss: { [weak self] in self?.dismiss() }
        )
        let height = content.fittedHeight
        content.frame = NSRect(x: 0, y: 0, width: paletteWidth, height: height)
        contentView = content

        position(beside: anchorCardRect, size: NSSize(width: paletteWidth, height: height))
        installDismissMonitors()
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func present() {
        alphaValue = 0
        orderFrontRegardless()
        if Tokens.Motion.reduceMotion {
            alphaValue = 1
            return
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            ctx.timingFunction = Tokens.Motion.timingFunction()
            animator().alphaValue = 1
        }
    }

    func dismiss() {
        removeMonitors()
        orderOut(nil)
        let cb = onDismiss
        onDismiss = nil
        cb?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { dismiss(); return } // Esc
        super.keyDown(with: event)
    }

    private func position(beside card: NSRect, size: NSSize) {
        let screen = NSScreen.screens.first { NSMouseInRect(NSPoint(x: card.midX, y: card.midY), $0.frame, false) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let gap: CGFloat = 10
        let rightX = card.maxX + gap
        let leftX = card.minX - gap - size.width
        let x: CGFloat
        if rightX + size.width <= visible.maxX - 8 {
            x = rightX
        } else if leftX >= visible.minX + 8 {
            x = leftX
        } else {
            x = max(visible.minX + 8, min(card.midX - size.width / 2, visible.maxX - size.width - 8))
        }
        let idealY = card.maxY - size.height
        let y = max(visible.minY + 10, min(idealY, visible.maxY - size.height - 10))
        setFrame(NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height), display: false)
    }

    private func installDismissMonitors() {
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown, event.keyCode == 53 {
                self.dismiss()
                return nil
            }
            if event.type == .leftMouseDown || event.type == .rightMouseDown {
                if event.window !== self {
                    self.dismiss()
                }
            }
            return event
        }
    }

    private func removeMonitors() {
        if let globalClickMonitor { NSEvent.removeMonitor(globalClickMonitor) }
        if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
        globalClickMonitor = nil
        localKeyMonitor = nil
    }
}

// MARK: - Palette Tactile Root View

@MainActor
private final class PaletteRootView: NSVisualEffectView {
    private let washLayer = CALayer()
    private let topHighlight = CALayer()
    private let mainStack = NSStackView()
    private(set) var fittedHeight: CGFloat = 340

    init(
        width: CGFloat,
        shelf: Shelf,
        items: [ShelfItem],
        movesOnDragOut: Bool,
        callbacks: ShelfActionPalettePanel.Callbacks,
        dismiss: @escaping () -> Void
    ) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 340))
        material = Tokens.Material.surfaceGlass
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 24
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 1.0
        layer?.insertSublayer(washLayer, at: 0)
        layer?.addSublayer(topHighlight)

        let pad: CGFloat = 12
        let innerW = width - pad * 2
        let hasItems = !items.isEmpty
        let hasImages = items.compactMap(\.fileURL).contains(where: FileActionRunner.isImage)

        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = 9
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(mainStack)

        // 1. Header: title/size + Copie | Déplacer segmented toggle
        let headerRow = NSView()
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        headerRow.heightAnchor.constraint(equalToConstant: 32).isActive = true

        let titleLabel = NSTextField(labelWithString: hasItems ? shelf.displayTitle : "Étagère vide")
        titleLabel.font = Tokens.Typography.rounded(ofSize: 13, weight: .semibold)
        titleLabel.textColor = Tokens.Color.inkPrimary
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let subText: String
        if !hasItems {
            subText = "Prête au dépôt"
        } else {
            let sizeStr = shelf.totalBytes > 0 ? shelf.formattedSize : shelf.formattedCount
            subText = sizeStr
        }
        let subLabel = NSTextField(labelWithString: subText)
        subLabel.font = Tokens.Typography.textMeta
        subLabel.textColor = Tokens.Color.inkSecondary
        subLabel.translatesAutoresizingMaskIntoConstraints = false

        let modeToggle = SegmentedModePill(isMove: movesOnDragOut) { isMove in
            callbacks.onToggleMoveMode(isMove)
        }
        modeToggle.translatesAutoresizingMaskIntoConstraints = false

        headerRow.addSubview(titleLabel)
        headerRow.addSubview(subLabel)
        headerRow.addSubview(modeToggle)
        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: headerRow.topAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor, constant: 2),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: modeToggle.leadingAnchor, constant: -8),
            subLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 1),
            subLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            modeToggle.trailingAnchor.constraint(equalTo: headerRow.trailingAnchor),
            modeToggle.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor)
        ])
        addRow(headerRow, width: innerW)

        // 2. 2x2 Tactile Action Tiles
        if hasItems {
            let t1 = GlassActionTile(symbol: "airplayaudio", fallbackSymbol: "square.and.arrow.up", title: "AirDrop", subtitle: "Envoyer vite", primary: true) {
                dismiss(); callbacks.onPerformAction(.airDrop)
            }
            let t2 = GlassActionTile(symbol: "doc.zipper", fallbackSymbol: "archivebox", title: "Archive ZIP", subtitle: "1 fichier", primary: false) {
                dismiss(); callbacks.onPerformAction(.zip)
            }
            let t3: GlassActionTile
            let t4: GlassActionTile
            if hasImages {
                t3 = GlassActionTile(symbol: "doc.richtext", fallbackSymbol: "doc", title: "Créer PDF", subtitle: "Pages", primary: false) {
                    dismiss(); callbacks.onPerformAction(.makePDF)
                }
                t4 = GlassActionTile(symbol: "photo.badge.arrow.down", fallbackSymbol: "photo", title: "JPEG", subtitle: "Convertir", primary: false) {
                    dismiss(); callbacks.onPerformAction(.convert(.jpeg))
                }
            } else {
                t3 = GlassActionTile(symbol: "folder.badge.plus", fallbackSymbol: "folder", title: "Copier vers", subtitle: "Choisir dossier", primary: false) {
                    dismiss(); callbacks.onCopyToFolder()
                }
                t4 = GlassActionTile(symbol: "link", fallbackSymbol: "doc.on.doc", title: "Chemins", subtitle: "Copier liens", primary: false) {
                    dismiss(); callbacks.onCopyPaths()
                }
            }
            addRow(twoColRow(t1, t2), width: innerW)
            addRow(twoColRow(t3, t4), width: innerW)

            // 3. 3-Column Pill Strip (Aperçu · Copier · Texte/Chemin)
            let p1 = GlassPillChip(symbol: "eye", title: "Aperçu") { dismiss(); callbacks.onQuickLook() }
            let p2 = GlassPillChip(symbol: "doc.on.doc", title: "Copier") { dismiss(); callbacks.onCopy() }
            let p3 = hasImages
                ? GlassPillChip(symbol: "text.viewfinder", title: "Texte") { dismiss(); callbacks.onPerformAction(.extractText) }
                : GlassPillChip(symbol: "doc.on.clipboard", title: "Coller") { dismiss(); callbacks.onPaste() }
            addRow(threeColRow(p1, p2, p3), width: innerW)
        } else {
            let t1 = GlassActionTile(symbol: "doc.on.clipboard", fallbackSymbol: "doc", title: "Presse-papiers", subtitle: "Coller ici", primary: true) {
                dismiss(); callbacks.onPaste()
            }
            let t2 = GlassActionTile(symbol: "gearshape", fallbackSymbol: "slider.horizontal.3", title: "Réglages", subtitle: "Préférences", primary: false) {
                dismiss(); callbacks.onOpenPreferences()
            }
            addRow(twoColRow(t1, t2), width: innerW)
        }

        // 4. Grouped Quick List Card
        var listItems: [GlassListRow] = []
        if hasItems {
            listItems.append(GlassListRow(symbol: "folder.badge.plus", title: "Copier vers un dossier…") {
                dismiss(); callbacks.onCopyToFolder()
            })
            if hasImages, let openImages = callbacks.onOpenImagesMenu {
                let row = GlassListRow(symbol: "photo.on.rectangle", title: "Images (convertir, taille…)") { }
                row.onClickWithView = { v in openImages(v, NSPoint(x: v.bounds.maxX - 4, y: v.bounds.midY)) }
                listItems.append(row)
            }
        }
        let moreRow = GlassListRow(symbol: "slider.horizontal.3", title: hasItems ? "Ouvrir avec · Renommer · Plus" : "Toutes les options…") { }
        moreRow.onClickWithView = { v in callbacks.onOpenNativeMenu(v, NSPoint(x: v.bounds.maxX - 4, y: v.bounds.midY)) }
        listItems.append(moreRow)
        addRow(GlassGroupBox(rows: listItems), width: innerW)

        // 5. Visual 8-Dot Color Bar
        let colorBar = ShelfColorDotBar(selected: shelf.color) { color in
            callbacks.onSetColor(color)
        }
        addRow(colorBar, width: innerW)

        // 6. 3-Column Footer
        let pinBtn = GlassFooterButton(
            symbol: shelf.isPinned ? "pin.fill" : "pin",
            title: shelf.isPinned ? "Épinglée" : "Épingler",
            accented: shelf.isPinned,
            destructive: false
        ) { dismiss(); callbacks.onTogglePin() }
        let dockBtn = GlassFooterButton(symbol: "sidebar.right", title: "Bord", accented: false, destructive: false) {
            dismiss(); callbacks.onDock()
        }
        let clearBtn = GlassFooterButton(
            symbol: hasItems ? "trash" : "xmark",
            title: hasItems ? "Vider" : "Fermer",
            accented: false,
            destructive: true
        ) { dismiss(); callbacks.onClearOrClose() }
        addRow(threeColRow(pinBtn, dockBtn, clearBtn), width: innerW)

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

    private func addRow(_ view: NSView, width: CGFloat) {
        mainStack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalToConstant: width).isActive = true
    }

    private func twoColRow(_ a: NSView, _ b: NSView) -> NSView {
        let s = NSStackView(views: [a, b])
        s.orientation = .horizontal
        s.distribution = .fillEqually
        s.spacing = 7
        return s
    }

    private func threeColRow(_ a: NSView, _ b: NSView, _ c: NSView) -> NSView {
        let s = NSStackView(views: [a, b, c])
        s.orientation = .horizontal
        s.distribution = .fillEqually
        s.spacing = 5
        return s
    }

    override func layout() {
        super.layout()
        washLayer.frame = bounds
        let sheenW = max(0, bounds.width - 36)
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

// MARK: - Shared Liquid Glass Popover Primitives (also reused by Top Menu Bar Popover)

@MainActor
final class GlassActionTile: NSView {
    private let primary: Bool
    private let iconBadge = NSView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subLabel = NSTextField(labelWithString: "")
    private var isHovered = false
    private var area: NSTrackingArea?
    private let onClick: () -> Void

    init(symbol: String, fallbackSymbol: String, title: String, subtitle: String, primary: Bool, onClick: @escaping () -> Void) {
        self.primary = primary
        self.onClick = onClick
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1.0
        heightAnchor.constraint(equalToConstant: 46).isActive = true

        iconBadge.wantsLayer = true
        iconBadge.layer?.cornerRadius = 14
        iconBadge.layer?.cornerCurve = .circular
        iconBadge.translatesAutoresizingMaskIntoConstraints = false

        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            ?? NSImage(systemSymbolName: fallbackSymbol, accessibilityDescription: title)
        iconView.image = img?.withSymbolConfiguration(.init(pointSize: 12.5, weight: .semibold))
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconBadge.addSubview(iconView)

        titleLabel.stringValue = title
        titleLabel.font = Tokens.Typography.rounded(ofSize: 11.5, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        subLabel.stringValue = subtitle
        subLabel.font = Tokens.Typography.rounded(ofSize: 9.5, weight: .regular)
        subLabel.lineBreakMode = .byTruncatingTail
        subLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconBadge)
        addSubview(titleLabel)
        addSubview(subLabel)

        NSLayoutConstraint.activate([
            iconBadge.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            iconBadge.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconBadge.widthAnchor.constraint(equalToConstant: 28),
            iconBadge.heightAnchor.constraint(equalToConstant: 28),

            iconView.centerXAnchor.constraint(equalTo: iconBadge.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconBadge.centerYAnchor),

            titleLabel.leadingAnchor.constraint(equalTo: iconBadge.trailingAnchor, constant: 8),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            titleLabel.bottomAnchor.constraint(equalTo: centerYAnchor, constant: 0.5),

            subLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subLabel.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),
            subLabel.topAnchor.constraint(equalTo: centerYAnchor, constant: 1)
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let a = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(a)
        area = a
    }
    override func mouseEntered(with event: NSEvent) { isHovered = true; applyColors() }
    override func mouseExited(with event: NSEvent) { isHovered = false; applyColors() }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseUp(with event: NSEvent) {
        if bounds.insetBy(dx: -4, dy: -4).contains(convert(event.locationInWindow, from: nil)) { onClick() }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); applyColors() }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            titleLabel.textColor = Tokens.Color.inkPrimary
            subLabel.textColor = Tokens.Color.inkSecondary
            if primary {
                layer?.backgroundColor = Tokens.Color.accentActiveSurface.withAlphaComponent(isHovered ? 0.30 : 0.20).cgColor
                layer?.borderColor = Tokens.Color.accentActive.withAlphaComponent(isHovered ? 0.55 : 0.32).cgColor
                iconBadge.layer?.backgroundColor = Tokens.Color.accentActive.cgColor
                iconView.contentTintColor = .white
            } else {
                layer?.backgroundColor = (isHovered ? Tokens.Color.accentActiveSurface : Tokens.Color.glassCardSurface).cgColor
                layer?.borderColor = (isHovered ? Tokens.Color.accentActive.withAlphaComponent(0.35) : Tokens.Color.glassCardBorder).cgColor
                iconBadge.layer?.backgroundColor = Tokens.Color.accentActiveSurface.cgColor
                iconView.contentTintColor = Tokens.Color.accentActive
            }
        }
    }
}

@MainActor
final class GlassPillChip: NSView {
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var isHovered = false
    private var area: NSTrackingArea?
    private let onClick: () -> Void

    init(symbol: String, title: String, onClick: @escaping () -> Void) {
        self.onClick = onClick
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 13
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1.0
        heightAnchor.constraint(equalToConstant: 26).isActive = true

        iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
        label.stringValue = title
        label.font = Tokens.Typography.rounded(ofSize: 10.5, weight: .semibold)
        let stack = NSStackView(views: [iconView, label])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 9),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -9),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        // Alone, the button wraps its content; in an equal-width row it is wider and the content stays centred
        let natural = widthAnchor.constraint(equalTo: stack.widthAnchor, constant: 18)
        natural.priority = .defaultLow
        natural.isActive = true
        stack.setHuggingPriority(.defaultHigh, for: .horizontal)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let a = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(a)
        area = a
    }
    override func mouseEntered(with event: NSEvent) { isHovered = true; applyColors() }
    override func mouseExited(with event: NSEvent) { isHovered = false; applyColors() }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseUp(with event: NSEvent) {
        if bounds.insetBy(dx: -4, dy: -4).contains(convert(event.locationInWindow, from: nil)) { onClick() }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); applyColors() }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (isHovered ? Tokens.Color.accentActiveSurface : Tokens.Color.glassCardSurface).cgColor
            layer?.borderColor = (isHovered ? Tokens.Color.accentActive.withAlphaComponent(0.35) : Tokens.Color.glassCardBorder).cgColor
            let ink = isHovered ? Tokens.Color.accentActive : Tokens.Color.inkPrimary
            iconView.contentTintColor = ink
            label.textColor = ink
        }
    }
}

@MainActor
final class GlassListRow: NSView {
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let chevron = NSImageView()
    private var isHovered = false
    private var area: NSTrackingArea?
    private let onClick: () -> Void
    var onClickWithView: ((NSView) -> Void)?

    init(symbol: String, title: String, subtitle: String? = nil, shortcut: String? = nil, onClick: @escaping () -> Void) {
        self.onClick = onClick
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        heightAnchor.constraint(equalToConstant: subtitle == nil ? 28 : 36).isActive = true

        iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        iconView.translatesAutoresizingMaskIntoConstraints = false

        label.stringValue = title
        label.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false

        chevron.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9.5, weight: .semibold))
        chevron.isHidden = shortcut != nil
        chevron.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconView)
        addSubview(label)
        addSubview(chevron)

        if let shortcut, !shortcut.isEmpty {
            let keys = NSTextField(labelWithString: shortcut)
            keys.font = Tokens.Typography.rounded(ofSize: 11, weight: .regular)
            keys.textColor = Tokens.Color.inkSecondary
            keys.translatesAutoresizingMaskIntoConstraints = false
            addSubview(keys)
            NSLayoutConstraint.activate([
                keys.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
                keys.centerYAnchor.constraint(equalTo: centerYAnchor),
                label.trailingAnchor.constraint(lessThanOrEqualTo: keys.leadingAnchor, constant: -8)
            ])
        }

        if let subtitle {
            let sub = NSTextField(labelWithString: subtitle)
            sub.font = Tokens.Typography.rounded(ofSize: 10, weight: .regular)
            sub.textColor = Tokens.Color.inkSecondary
            sub.lineBreakMode = .byTruncatingTail
            sub.translatesAutoresizingMaskIntoConstraints = false
            addSubview(sub)
            NSLayoutConstraint.activate([
                label.bottomAnchor.constraint(equalTo: centerYAnchor, constant: 1),
                sub.leadingAnchor.constraint(equalTo: label.leadingAnchor),
                sub.trailingAnchor.constraint(lessThanOrEqualTo: chevron.leadingAnchor, constant: -6),
                sub.topAnchor.constraint(equalTo: centerYAnchor, constant: 1)
            ])
        } else {
            label.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 16),

            label.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            label.trailingAnchor.constraint(lessThanOrEqualTo: chevron.leadingAnchor, constant: -6),

            chevron.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            chevron.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let a = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(a)
        area = a
    }
    override func mouseEntered(with event: NSEvent) { isHovered = true; applyColors() }
    override func mouseExited(with event: NSEvent) { isHovered = false; applyColors() }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseUp(with event: NSEvent) {
        guard bounds.insetBy(dx: -4, dy: -4).contains(convert(event.locationInWindow, from: nil)) else { return }
        if let onClickWithView { onClickWithView(self) } else { onClick() }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); applyColors() }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let active = isHovered
            layer?.backgroundColor = active ? Tokens.Color.accentActiveSurface.cgColor : NSColor.clear.cgColor
            let ink = active ? Tokens.Color.accentActive : Tokens.Color.inkPrimary
            iconView.contentTintColor = active ? Tokens.Color.accentActive : Tokens.Color.inkSecondary
            label.textColor = ink
            chevron.contentTintColor = Tokens.Color.inkSecondary
        }
    }
}

@MainActor
final class GlassGroupBox: NSView {
    init(rows: [NSView]) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1.0

        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        for row in rows { row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4)
        ])
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); applyColors() }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Tokens.Color.glassCardSurface.cgColor
            layer?.borderColor = Tokens.Color.glassCardBorder.cgColor
        }
    }
}

@MainActor
final class GlassFooterButton: NSView {
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let accented: Bool
    private let destructive: Bool
    private let plain: Bool
    private var isHovered = false
    private var area: NSTrackingArea?
    private let onClick: () -> Void

    /// `plain` drops the box: secondary commands stay quiet until the pointer reaches them.
    init(symbol: String? = nil, title: String, accented: Bool = false, destructive: Bool = false, plain: Bool = false, onClick: @escaping () -> Void) {
        self.accented = accented
        self.destructive = destructive
        self.plain = plain
        self.onClick = onClick
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.borderWidth = plain ? 0 : 1.0
        heightAnchor.constraint(equalToConstant: plain ? 24 : 28).isActive = true

        iconView.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: title) }?
            .withSymbolConfiguration(.init(pointSize: 10.5, weight: .semibold))
        iconView.isHidden = symbol == nil
        label.stringValue = title
        label.font = Tokens.Typography.rounded(ofSize: 10.5, weight: .semibold)
        let stack = NSStackView(views: [iconView, label])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 9),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -9),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        // Alone, the button wraps its content; in an equal-width row it is wider and the content stays centred
        let natural = widthAnchor.constraint(equalTo: stack.widthAnchor, constant: 18)
        natural.priority = .defaultLow
        natural.isActive = true
        stack.setHuggingPriority(.defaultHigh, for: .horizontal)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let a = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(a)
        area = a
    }
    override func mouseEntered(with event: NSEvent) { isHovered = true; applyColors() }
    override func mouseExited(with event: NSEvent) { isHovered = false; applyColors() }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseUp(with event: NSEvent) {
        if bounds.insetBy(dx: -4, dy: -4).contains(convert(event.locationInWindow, from: nil)) { onClick() }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); applyColors() }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let ink: NSColor
            if destructive {
                ink = Tokens.Color.destructiveInk
            } else if accented || isHovered {
                ink = Tokens.Color.accentActive
            } else {
                ink = plain ? Tokens.Color.inkSecondary : Tokens.Color.inkPrimary
            }
            iconView.contentTintColor = ink
            label.textColor = ink
            let rest = plain ? NSColor.clear : Tokens.Color.glassCardSurface
            layer?.backgroundColor = (accented || isHovered ? Tokens.Color.accentActiveSurface : rest).cgColor
            layer?.borderColor = Tokens.Color.glassCardBorder.cgColor
        }
    }
}

@MainActor
private final class SegmentedModePill: NSView {
    private var isMove: Bool
    private let copyBtn = NSButton(title: "Copie", target: nil, action: nil)
    private let moveBtn = NSButton(title: "Déplacer", target: nil, action: nil)
    private let onToggle: (Bool) -> Void

    init(isMove: Bool, onToggle: @escaping (Bool) -> Void) {
        self.isMove = isMove
        self.onToggle = onToggle
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.cornerCurve = .continuous

        for (idx, btn) in [copyBtn, moveBtn].enumerated() {
            btn.isBordered = false
            btn.wantsLayer = true
            btn.layer?.cornerRadius = 9
            btn.layer?.cornerCurve = .continuous
            btn.font = Tokens.Typography.rounded(ofSize: 10, weight: .semibold)
            btn.tag = idx
            btn.target = self
            btn.action = #selector(picked(_:))
            btn.translatesAutoresizingMaskIntoConstraints = false
            addSubview(btn)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 22),
            copyBtn.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            copyBtn.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            copyBtn.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            copyBtn.widthAnchor.constraint(equalToConstant: 46),

            moveBtn.leadingAnchor.constraint(equalTo: copyBtn.trailingAnchor, constant: 2),
            moveBtn.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            moveBtn.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            moveBtn.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            moveBtn.widthAnchor.constraint(equalToConstant: 56)
        ])
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    @objc private func picked(_ sender: NSButton) {
        let next = sender.tag == 1
        guard next != isMove else { return }
        isMove = next
        applyColors()
        onToggle(isMove)
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); applyColors() }

    private func applyColors() {
        let isMoveMode = isMove
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Tokens.Color.iconButtonHover.cgColor
            applyButtonStyle(copyBtn, active: !isMoveMode)
            applyButtonStyle(moveBtn, active: isMoveMode)
        }
    }

    private func applyButtonStyle(_ btn: NSButton, active: Bool) {
        btn.layer?.backgroundColor = active ? Tokens.Color.accentActive.cgColor : NSColor.clear.cgColor
        let color = active ? NSColor.white : Tokens.Color.inkSecondary
        btn.attributedTitle = NSAttributedString(
            string: btn.title,
            attributes: [.font: Tokens.Typography.rounded(ofSize: 10, weight: .semibold), .foregroundColor: color]
        )
    }
}

@MainActor
private final class ShelfColorDotBar: NSView {
    private var selected: ShelfColor?
    private var buttons: [(ShelfColor?, NSButton)] = []
    private let onPick: (ShelfColor?) -> Void

    init(selected: ShelfColor?, onPick: @escaping (ShelfColor?) -> Void) {
        self.selected = selected
        self.onPick = onPick
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1.0
        heightAnchor.constraint(equalToConstant: 30).isActive = true

        let label = NSTextField(labelWithString: "Couleur")
        label.font = Tokens.Typography.rounded(ofSize: 10, weight: .semibold)
        label.textColor = Tokens.Color.inkSecondary
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        let dots = NSStackView()
        dots.orientation = .horizontal
        dots.alignment = .centerY
        dots.spacing = 5
        dots.translatesAutoresizingMaskIntoConstraints = false
        addSubview(dots)

        let choices: [ShelfColor?] = [nil] + ShelfColor.allCases
        for (idx, color) in choices.enumerated() {
            let btn = ColorDotButton(frame: NSRect(x: 0, y: 0, width: 16, height: 16))
            btn.title = ""
            btn.isBordered = false
            btn.wantsLayer = true
            btn.layer?.cornerRadius = 8
            btn.layer?.cornerCurve = .circular
            btn.tag = idx
            btn.target = self
            btn.action = #selector(picked(_:))
            btn.toolTip = color?.label ?? "Aucune couleur"
            btn.translatesAutoresizingMaskIntoConstraints = false
            btn.widthAnchor.constraint(equalToConstant: 16).isActive = true
            btn.heightAnchor.constraint(equalToConstant: 16).isActive = true
            if color == nil {
                btn.image = NSImage(systemSymbolName: "nosign", accessibilityDescription: "Aucune")?
                    .withSymbolConfiguration(.init(pointSize: 10, weight: .medium))
                btn.imageScaling = .scaleProportionallyDown
            }
            dots.addArrangedSubview(btn)
            buttons.append((color, btn))
        }

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            dots.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            dots.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    @objc private func picked(_ sender: NSButton) {
        let choices: [ShelfColor?] = [nil] + ShelfColor.allCases
        guard choices.indices.contains(sender.tag) else { return }
        selected = choices[sender.tag]
        applyColors()
        onPick(selected)
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); applyColors() }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Tokens.Color.glassCardSurface.cgColor
            layer?.borderColor = Tokens.Color.glassCardBorder.cgColor
            for (color, btn) in buttons {
                let isSelected = (color == selected)
                if let color {
                    btn.layer?.backgroundColor = Tokens.shelfTint(color).cgColor
                } else {
                    btn.layer?.backgroundColor = Tokens.Color.iconButtonHover.cgColor
                    btn.contentTintColor = Tokens.Color.inkSecondary
                }
                btn.layer?.borderWidth = isSelected ? 2.0 : 1.0
                btn.layer?.borderColor = (isSelected ? Tokens.Color.accentActive : NSColor.white.withAlphaComponent(0.75)).cgColor
            }
        }
    }
}

/// A symbol gives `NSButton` extra alignment insets that would stretch the dot into an oval.
@MainActor
private final class ColorDotButton: NSButton {
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }
}
