import AppKit

/// Settings, "La vitrine": one piece of glass like the two menus, round buttons for the pages, a small pocket
/// that shows what the settings do, then one setting per line.
/// Created only when requested and released on close.
@MainActor
public final class PreferencesWindowController: NSWindowController, NSWindowDelegate {
    public enum Tab: String, CaseIterable {
        case general, shelf, triggers, actions, folders, updates

        var label: String {
            switch self {
            case .general: return "Général"
            case .shelf: return "Étagère"
            case .triggers: return "Déclencheurs"
            case .actions: return "Actions"
            case .folders: return "Dossiers"
            case .updates: return "Mises à jour"
            }
        }

        var symbolName: String {
            switch self {
            case .general: return "slider.horizontal.3"
            case .shelf: return "tray"
            case .triggers: return "cursorarrow.motionlines"
            case .actions: return "star"
            case .folders: return "folder"
            case .updates: return "arrow.down.circle"
            }
        }
    }

    private typealias Layout = Tokens.Layout
    private static var contentWidth: CGFloat { Layout.settingsWidth - Layout.settingsMargin * 2 }

    let preferences: PreferencesStore
    let updates: UpdateSettings?
    let onRecordingShortcut: (Bool) -> Void
    let takenShortcuts: () -> Set<GlobalHotKeyManager.Action>
    private let onCloseCallback: () -> Void
    private var selectedTab: Tab = .general

    private let stage = SettingsStageView()
    private let listArea = NSView()
    private let listFade = CAGradientLayer()
    private var tabButtons: [Tab: SettingsTabButton] = [:]
    /// Page currently listed: only the same page keeps its scroll position.
    private var listedTab: Tab?

    static let restingHint = "Clique sur un raccourci pour le changer."
    static let recordingHint = "Échap pour annuler, ⌫ pour enlever le raccourci."
    let shortcutHint = SectionNote("")
    var recorders: [ShortcutRecorderView] = []

    public init(
        preferences: PreferencesStore,
        updates: UpdateSettings? = nil,
        onRecordingShortcut: @escaping (Bool) -> Void,
        takenShortcuts: @escaping () -> Set<GlobalHotKeyManager.Action> = { [] },
        onClose: @escaping () -> Void
    ) {
        self.preferences = preferences
        self.updates = updates
        self.onRecordingShortcut = onRecordingShortcut
        self.takenShortcuts = takenShortcuts
        self.onCloseCallback = onClose

        // Same height for every page: the window never jumps under the pointer
        let window = SettingsWindow(
            contentRect: NSRect(x: 0, y: 0, width: Layout.settingsWidth, height: Layout.settingsHeight),
            styleMask: [.borderless, .closable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.setAccessibilitySubrole(.standardWindow)

        super.init(window: window)
        window.delegate = self
        let root = SettingsRootView(frame: NSRect(x: 0, y: 0, width: Layout.settingsWidth, height: Layout.settingsHeight))
        window.contentView = root
        buildShell(in: root)
        showSelectedPage()
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    public func select(_ tab: Tab?) {
        guard let tab else { return }
        selectedTab = tab
        updateTabs()
        showSelectedPage()
    }

    /// Deferred, so a control is never removed while it is still handling its own click.
    public func refreshState() {
        Task { [weak self] in self?.showSelectedPage() }
    }

    /// A check just ended: the other pages stay as they are, a shortcut may be being recorded there.
    func refreshUpdates() {
        updateTabs()
        if selectedTab == .updates { refreshState() }
    }

    // MARK: - Shell

    private func buildShell(in root: NSView) {
        // No updates outside of a real Posa.app: no page about them either
        let tabs = NSStackView(views: Tab.allCases.filter { $0 != .updates || updates != nil }.map { tab in
            let button = SettingsTabButton(tab.label, symbol: tab.symbolName) { [weak self] in self?.select(tab) }
            tabButtons[tab] = button
            return button
        })
        tabs.distribution = .fillEqually
        tabs.spacing = 0
        let close = SettingsCloseButton { [weak self] in self?.window?.close() }

        // Lines fade out at both ends instead of being cut
        listArea.wantsLayer = true
        listFade.colors = [NSColor.clear, .black, .black, .clear].map(\.cgColor)
        listFade.startPoint = CGPoint(x: 0.5, y: 0)
        listFade.endPoint = CGPoint(x: 0.5, y: 1)
        listArea.layer?.mask = listFade

        for view in [tabs, stage, listArea, close] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        let margin = Layout.settingsMargin
        NSLayoutConstraint.activate([
            tabs.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            tabs.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: margin),
            // Leaves the corner to the cross
            tabs.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -38),

            close.centerXAnchor.constraint(equalTo: root.trailingAnchor, constant: -29),
            close.centerYAnchor.constraint(equalTo: root.topAnchor, constant: 28),

            stage.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: margin),
            stage.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: margin),
            stage.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -margin),

            listArea.topAnchor.constraint(equalTo: stage.bottomAnchor),
            listArea.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            listArea.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            listArea.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
        root.layoutSubtreeIfNeeded()
        updateTabs()
    }

    private func updateTabs() {
        for (tab, button) in tabButtons {
            button.isSelected = tab == selectedTab
            // The open page already says it
            button.showsBadge = tab == .updates && tab != selectedTab && updates?.pendingVersion() != nil
        }
    }

    /// The pocket follows every change of the page below it.
    func updateStage() {
        let scene: SettingsStageView.Scene
        switch selectedTab {
        case .general: scene = .screen(icon: preferences.menuBarIcon, position: preferences.newShelfPosition)
        case .shelf: scene = .shelf(moves: preferences.movesOnDragOut, docks: preferences.docksAfterDrop)
        case .triggers: scene = .shake(isOn: preferences.shakeTriggerEnabled)
        case .actions: scene = .droplets(preferences.instantActions.map(\.symbolName))
        case .folders:
            let folders = preferences.watchedFolders
            let title = switch folders.count {
            case 0: "Aucun dossier surveillé"
            case 1: folders[0].url.lastPathComponent
            default: "\(folders.count) dossiers surveillés"
            }
            scene = .words(title: title, detail: "", symbol: "folder")
        case .updates:
            let checked = updates?.lastCheck().map { "Dernière vérification : \(Self.checkDate.string(from: $0))." } ?? "Pas encore vérifié."
            let version = updates?.version ?? ""
            scene = updates?.pendingVersion().map {
                .words(title: "Posa \($0) est disponible", detail: "Tu utilises la \(version).", symbol: nil)
            } ?? .words(title: "Posa \(version)", detail: checked, symbol: nil)
        }
        stage.show(scene, isColored: preferences.colorsNewShelves)
    }

    // MARK: - Pages

    private func showSelectedPage() {
        guard let window, let root = window.contentView else { return }
        stopRecording()
        recorders = []
        updateStage()

        let old = listArea.subviews.first as? NSScrollView
        let scrolled = listedTab == selectedTab ? old?.contentView.bounds.origin ?? .zero : .zero
        listedTab = selectedTab
        if let old { NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: old.contentView) }
        old?.removeFromSuperview()

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false

        var previous: NSView?
        for view in sections(for: selectedTab) {
            stack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            if let previous { stack.setCustomSpacing(Self.spacing(from: previous, to: view), after: previous) }
            previous = view
        }

        let document = FlippedView()
        document.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: document.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: Layout.settingsMargin),
            stack.widthAnchor.constraint(equalToConstant: Self.contentWidth)
        ])
        document.setFrameSize(NSSize(width: Layout.settingsWidth, height: ceil(stack.fittingSize.height) + 16 + 24))

        fitToScreen(window)
        root.layoutSubtreeIfNeeded()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        listFade.frame = listArea.bounds
        let height = max(listArea.bounds.height, 48)
        listFade.locations = [0, 24 / height, 1 - 14 / height, 1].map { NSNumber(value: $0) }
        CATransaction.commit()

        let scroll = OverlayScrollView(frame: listArea.bounds)
        scroll.autoresizingMask = [.width, .height]
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = document.frame.height > listArea.bounds.height
        scroll.autohidesScrollers = true
        scroll.verticalScrollElasticity = .automatic
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = document
        listArea.addSubview(scroll)
        // The lines move under a still pointer
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(listScrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)

        window.title = "Réglages de Posa, \(selectedTab.label)"
        scroll.contentView.scroll(to: scrolled)
        scroll.reflectScrolledClipView(scroll.contentView)
        window.recalculateKeyViewLoop()
    }

    @objc private func listScrolled() { HoverFocus.recheck() }

    /// Shorter only on a screen too small for it.
    private func fitToScreen(_ window: NSWindow) {
        guard let visible = (window.screen ?? .main)?.visibleFrame else { return }
        var frame = window.frame
        frame.size.height = min(Layout.settingsHeight, visible.height - 24)
        guard frame.height != window.frame.height else { return }
        frame.origin.y = min(max(window.frame.maxY - frame.height, visible.minY), visible.maxY - frame.height)
        window.setFrame(frame, display: true)
    }

    /// A title belongs to what follows it, a note to what precedes it.
    private static func spacing(from previous: NSView, to next: NSView) -> CGFloat {
        if next is SectionHeader { return 20 }
        if previous is SectionHeader { return next is SettingsLine ? 4 : 6 }
        if next is SectionNote { return 6 }
        return next is SettingsLine && previous is SettingsLine ? 0 : 8
    }

    private func stopRecording() {
        recorders.forEach { $0.endRecording() }
    }

    public func windowDidResignKey(_ notification: Notification) {
        stopRecording()
        HoverFocus.clear()
    }

    public func windowWillClose(_ notification: Notification) {
        stopRecording()
        onCloseCallback()
    }
}

// MARK: - Window

/// Borderless like the menus, but a real window: it takes the keyboard. Esc and ⌘W close it.
private final class SettingsWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func cancelOperation(_ sender: Any?) { close() }
    /// AppKit does not turn Esc into `cancelOperation` for a window without a cancel button.
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { close() } else { super.keyDown(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Views first: a shortcut being recorded takes every key
        if super.performKeyEquivalent(with: event) { return true }
        guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.charactersIgnoringModifiers == "w" else { return false }
        close()
        return true
    }
}

/// The glass of the window. Everything that is not a control moves it.
@MainActor
private final class SettingsRootView: PocketGlassView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setCorners(top: Tokens.Layout.menuCornerRadius, bottom: Tokens.Layout.menuCornerRadius)
        applyGlass(color: nil, isLit: false)
    }

    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
}

@MainActor
final class SectionHeader: NSStackView {
    convenience init(_ text: String) {
        let label = MenuControl.label(text, Tokens.Typography.textPrefsSection)
        label.textColor = Tokens.Color.inkPrimary
        self.init(views: [label])
        edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
    }
}

@MainActor
final class SectionNote: NSStackView {
    private(set) var label = NSTextField()

    convenience init(_ text: String) {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 11.5)
        label.textColor = Tokens.Color.inkSecondary
        label.isSelectable = false
        label.preferredMaxLayoutWidth = Tokens.Layout.settingsWidth - Tokens.Layout.settingsMargin * 2 - 20
        self.init(views: [label])
        self.label = label
        edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
final class ActionButton: NSButton {
    private var onClick: (() -> Void)?

    convenience init(title: String, onClick: @escaping () -> Void) {
        self.init(title: title, target: nil, action: #selector(clicked))
        target = self
        self.onClick = onClick
    }

    @objc private func clicked() { onClick?() }
}
