import AppKit
import Foundation

/// Menu of a shelf, beside its pocket: three round gestures, then one action per line. The rest is on pages that open in place.
/// Created on demand and released completely on close (0 MB idle RAM, 0% idle CPU).
@MainActor
final class ShelfActionPalettePanel: NSPanel {
    struct Callbacks {
        var onPerformAction: (FileAction) -> Void
        var onQuickLook: () -> Void
        var onCopy: () -> Void
        var onCopyToFolder: () -> Void
        var onPaste: () -> Void
        var onToggleMoveMode: (Bool) -> Void
        var onSetColor: (ShelfColor?) -> Void
        var onTogglePin: () -> Void
        var onDock: () -> Void
        var onClearOrClose: () -> Void
        var onOpenPreferences: () -> Void
        /// Content of the pages, built only when they are opened.
        var imageEntries: () -> [NSMenuItem]
        var otherEntries: () -> [NSMenuItem]
        var optionEntries: () -> [NSMenuItem]
    }

    private let content: PaletteRootView
    private var top: CGFloat = 0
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
        content = PaletteRootView(shelf: shelf, items: items, movesOnDragOut: movesOnDragOut, callbacks: callbacks)
        let width = Tokens.Layout.paletteWidth
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 340),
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

        content.dismiss = { [weak self] in self?.dismiss() }
        content.onPageChange = { [weak self] in self?.fitPage() }
        contentView = content
        position(beside: anchorCardRect, size: NSSize(width: width, height: content.fittedHeight))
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
        if event.keyCode == 53 { goBackOrDismiss(); return }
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
        top = y.rounded() + size.height
        setFrame(NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height), display: false)
    }

    /// The top stays where it is, the bottom follows the page.
    private func fitPage() {
        let height = content.fittedHeight
        let visible = (screen ?? .main)?.visibleFrame ?? frame
        let y = max(visible.minY + 10, min(top - height, visible.maxY - height - 10))
        setFrame(NSRect(x: frame.minX, y: y.rounded(), width: frame.width, height: height), display: true)
        invalidateShadow()
    }

    /// Escape: back to the first page, then out.
    private func goBackOrDismiss() {
        if !content.goBack() { dismiss() }
    }

    private func installDismissMonitors() {
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown, event.keyCode == 53 {
                self.goBackOrDismiss()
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

// MARK: - Pages

@MainActor
final class PaletteRootView: PocketGlassView {
    private typealias Layout = Tokens.Layout
    private typealias Page = (title: String, views: () -> [NSView])

    private let shelf: Shelf
    private let items: [ShelfItem]
    // Kept up to date: the page is redrawn when the user comes back to it
    private var color: ShelfColor?
    private var movesOnDragOut: Bool
    private let callbacks: ShelfActionPalettePanel.Callbacks
    private let stack = NSStackView()
    private var pages: [Page] = []
    private(set) var fittedHeight: CGFloat = 0
    var dismiss: () -> Void = {}
    var onPageChange: () -> Void = {}

    init(shelf: Shelf, items: [ShelfItem], movesOnDragOut: Bool, callbacks: ShelfActionPalettePanel.Callbacks) {
        self.shelf = shelf
        self.items = items
        self.movesOnDragOut = movesOnDragOut
        color = shelf.color
        self.callbacks = callbacks
        super.init(frame: NSRect(x: 0, y: 0, width: Layout.paletteWidth, height: 340))
        setCorners(top: Layout.menuCornerRadius, bottom: Layout.menuCornerRadius)
        applyGlass(color: nil, isLit: false)

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: Layout.menuPadding),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Layout.palettePadding),
            stack.widthAnchor.constraint(equalToConstant: Layout.paletteWidth - Layout.palettePadding * 2)
        ])
        showPage()
    }

    private func showPage() {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        var views = pages.last?.views() ?? rootViews()
        if let page = pages.last {
            views.insert(MenuTextButton(page.title, symbol: "chevron.left", isBack: true) { [weak self] in _ = self?.goBack() }, at: 0)
        }
        for view in views {
            stack.addArrangedSubview(view)
            if !(view is MenuTextButton) { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        }
        if !pages.isEmpty { stack.setCustomSpacing(8, after: views[0]) }
        stack.layoutSubtreeIfNeeded()
        fittedHeight = ceil(stack.fittingSize.height) + Layout.menuPadding + Layout.palettePadding
        setFrameSize(NSSize(width: Layout.paletteWidth, height: fittedHeight))
        onPageChange()
    }

    /// Deferred: a row is never removed while it is still handling its own click.
    private func open(_ title: String, _ views: @escaping () -> [NSView]) {
        pages.append((title, views))
        Task { [weak self] in self?.showPage() }
    }

    func goBack() -> Bool {
        guard !pages.isEmpty else { return false }
        pages.removeLast()
        Task { [weak self] in self?.showPage() }
        return true
    }

    /// The menu leaves first, so that a dialog or a share sheet never opens behind it.
    private func run(_ action: @escaping () -> Void) -> () -> Void {
        { [weak self] in
            self?.dismiss()
            action()
        }
    }

    // MARK: First page

    private func rootViews() -> [NSView] {
        var views: [NSView] = [heading()]
        let files = items.compactMap(\.fileURL)
        if items.isEmpty {
            views.append(MenuRow("Coller le presse-papiers", symbol: "doc.on.clipboard", onClick: run(callbacks.onPaste)))
        } else {
            let round = NSStackView(views: [
                MenuRoundButton("AirDrop", symbol: "dot.radiowaves.left.and.right", isMain: true, onClick: run { [callbacks] in callbacks.onPerformAction(.airDrop) }),
                MenuRoundButton("Copier", symbol: "doc.on.doc", onClick: run(callbacks.onCopy)),
                MenuRoundButton("Aperçu", symbol: "eye", onClick: run(callbacks.onQuickLook))
            ])
            round.distribution = .fillEqually
            round.spacing = 0
            views += [round, MenuHairline(inset: 8)]
            if !files.isEmpty {
                views.append(MenuRow("Copier dans un dossier…", symbol: "folder.badge.plus", onClick: run(callbacks.onCopyToFolder)))
                views.append(MenuRow("Créer un ZIP", symbol: "archivebox", onClick: run { [callbacks] in callbacks.onPerformAction(.zip) }))
            }
            if files.contains(where: FileActionRunner.isImage) {
                views.append(page("Images", symbol: "photo", callbacks.imageEntries))
            }
            views.append(page("Autres actions", symbol: "ellipsis.circle", callbacks.otherEntries))
        }
        views += [
            MenuHairline(inset: 8),
            MenuRow("Ranger au bord", symbol: "sidebar.right", onClick: run(callbacks.onDock)),
            MenuRow(shelf.isPinned ? "Ne plus épingler" : "Épingler", symbol: shelf.isPinned ? "pin.slash" : "pin", onClick: run(callbacks.onTogglePin)),
            MenuRow("Couleur et options", symbol: "paintpalette", kind: .page) { [weak self] in
                self?.open("Couleur et options") { self?.optionViews() ?? [] }
            },
            MenuHairline(inset: 8)
        ]
        views.append(shelf.isEmpty
            ? MenuRow("Fermer l'étagère", symbol: "xmark", onClick: run(callbacks.onClearOrClose))
            : MenuRow("Vider l'étagère", symbol: "trash", kind: .destructive, onClick: run(callbacks.onClearOrClose)))
        return views
    }

    private func heading() -> NSView {
        let part = items.count < shelf.items.count && !items.isEmpty
        let name = MenuControl.label(
            shelf.isEmpty ? "Étagère vide" : (part ? "\(items.count) sur \(shelf.items.count)" : shelf.shortTitle), Tokens.Typography.rounded(ofSize: 15, weight: .semibold)
        )
        name.textColor = Tokens.Color.inkPrimary
        name.lineBreakMode = .byTruncatingMiddle
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let size = MenuControl.label(shelf.totalBytes > 0 && !part ? shelf.formattedSize : "", Tokens.Typography.rounded(ofSize: 12, weight: .regular, tabular: true))
        size.textColor = Tokens.Color.inkSecondary
        let row = NSStackView(views: [name, size, NSView()])
        row.alignment = .firstBaseline
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 14, right: 8)
        return row
    }

    // MARK: Other pages

    private func page(_ title: String, symbol: String, _ entries: @escaping () -> [NSMenuItem]) -> NSView {
        MenuRow(title, symbol: symbol, kind: .page) { [weak self] in
            self?.open(title) { self?.rows(for: entries()) ?? [] }
        }
    }

    /// Draws ordinary menu items as lines: submenus become pages, checked items keep their mark.
    private func rows(for entries: [NSMenuItem]) -> [NSView] {
        entries.map { entry in
            if entry.isSeparatorItem { return MenuHairline(inset: 8) }
            if entry.isSectionHeader || (entry.submenu == nil && entry.action == nil) { return Self.caption(entry.title) }
            let image = entry.image?.withSymbolConfiguration(.init(pointSize: 14, weight: .regular)) ?? entry.image
            if let submenu = entry.submenu {
                return MenuRow(entry.title, image: image, kind: .page, isEnabled: entry.isEnabled) { [weak self] in
                    self?.open(entry.title) {
                        (submenu as? LazyMenu)?.menuNeedsUpdate(submenu)
                        return self?.rows(for: submenu.items) ?? []
                    }
                }
            }
            return MenuRow(
                entry.title, image: image, kind: entry.state == .on ? .checked : .plain, isEnabled: entry.isEnabled,
                onClick: run { (entry as? ActionMenuItem)?.run() }
            )
        }
    }

    private func optionViews() -> [NSView] {
        let colors = ColorDotBar(selected: color) { [weak self] in
            self?.color = $0
            self?.callbacks.onSetColor($0)
        }
        let mode = MenuModePicker(isMove: movesOnDragOut) { [weak self] in
            self?.movesOnDragOut = $0
            self?.callbacks.onToggleMoveMode($0)
        }
        return [Self.caption("Couleur"), colors, Self.caption("Quand un fichier sort"), mode, MenuHairline(inset: 8)]
            + rows(for: callbacks.optionEntries())
            + [MenuRow("Réglages de Posa…", symbol: "gearshape", onClick: run(callbacks.onOpenPreferences))]
    }

    private static func caption(_ text: String) -> NSView {
        let label = MenuControl.label(text, .systemFont(ofSize: 12))
        label.textColor = Tokens.Color.inkSecondary
        let row = NSStackView(views: [label])
        row.edgeInsets = NSEdgeInsets(top: 7, left: 10, bottom: 7, right: 10)
        return row
    }
}

/// Copier | Déplacer, half the width each.
@MainActor
private final class MenuModePicker: NSView {
    private static let margin: CGFloat = 8
    private let track = CALayer()
    private var isMove: Bool
    private let buttons = ["Copier", "Déplacer"].map { NSButton(title: $0, target: nil, action: nil) }
    private let onToggle: (Bool) -> Void

    init(isMove: Bool, onToggle: @escaping (Bool) -> Void) {
        self.isMove = isMove
        self.onToggle = onToggle
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        track.cornerRadius = 12
        track.cornerCurve = .continuous
        layer?.addSublayer(track)
        for (index, button) in buttons.enumerated() {
            button.isBordered = false
            button.wantsLayer = true
            button.layer?.cornerRadius = 9
            button.layer?.cornerCurve = .continuous
            button.tag = index
            button.target = self
            button.action = #selector(picked(_:))
        }
        let stack = NSStackView(views: buttons)
        stack.distribution = .fillEqually
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 38),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 3 + Self.margin),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3 - Self.margin)
        ])
        buttons.forEach { $0.heightAnchor.constraint(equalTo: stack.heightAnchor).isActive = true }
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func layout() {
        super.layout()
        track.frame = bounds.insetBy(dx: Self.margin, dy: 0)
    }

    @objc private func picked(_ sender: NSButton) {
        guard (sender.tag == 1) != isMove else { return }
        isMove.toggle()
        applyColors()
        onToggle(isMove)
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); applyColors() }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            track.backgroundColor = Tokens.Color.iconButtonHover.cgColor
            for button in buttons {
                let isOn = (button.tag == 1) == isMove
                button.layer?.backgroundColor = (isOn ? Tokens.Color.actionFill : .clear).cgColor
                button.attributedTitle = NSAttributedString(string: button.title, attributes: [
                    .font: NSFont.systemFont(ofSize: 12.5, weight: .medium), .foregroundColor: isOn ? NSColor.white : Tokens.Color.inkPrimary
                ])
                button.setAccessibilityValue(isOn ? "choisi" : nil)
            }
        }
    }
}

@MainActor
private final class ColorDotBar: NSView {
    private var selected: ShelfColor?
    private var buttons: [(ShelfColor?, NSButton)] = []
    private let onPick: (ShelfColor?) -> Void

    init(selected: ShelfColor?, onPick: @escaping (ShelfColor?) -> Void) {
        self.selected = selected
        self.onPick = onPick
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        heightAnchor.constraint(equalToConstant: 34).isActive = true

        let dots = NSStackView()
        dots.orientation = .horizontal
        dots.alignment = .centerY
        dots.distribution = .equalSpacing
        dots.spacing = 4 // smallest gap: nine dots fit the width
        dots.translatesAutoresizingMaskIntoConstraints = false
        addSubview(dots)

        let choices: [ShelfColor?] = [nil] + ShelfColor.allCases
        for (idx, color) in choices.enumerated() {
            let btn = ColorDotButton(frame: NSRect(x: 0, y: 0, width: 22, height: 22))
            btn.title = ""
            btn.isBordered = false
            btn.wantsLayer = true
            btn.layer?.cornerRadius = 11
            btn.layer?.cornerCurve = .circular
            btn.tag = idx
            btn.target = self
            btn.action = #selector(picked(_:))
            btn.toolTip = color?.label ?? "Aucune couleur"
            btn.translatesAutoresizingMaskIntoConstraints = false
            btn.widthAnchor.constraint(equalToConstant: 22).isActive = true
            btn.heightAnchor.constraint(equalToConstant: 22).isActive = true
            if color == nil {
                btn.image = NSImage(systemSymbolName: "nosign", accessibilityDescription: "Aucune")?
                    .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
                btn.imageScaling = .scaleProportionallyDown
            }
            dots.addArrangedSubview(btn)
            buttons.append((color, btn))
        }

        NSLayoutConstraint.activate([
            dots.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            dots.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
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
