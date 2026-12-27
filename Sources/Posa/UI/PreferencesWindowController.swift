import AppKit
import ServiceManagement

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

    private let preferences: PreferencesStore
    private let updates: UpdateSettings?
    private let onRecordingShortcut: (Bool) -> Void
    private let onCloseCallback: () -> Void
    private var selectedTab: Tab = .general

    private let stage = SettingsStageView()
    private let listArea = NSView()
    private let listFade = CAGradientLayer()
    private var tabButtons: [Tab: SettingsTabButton] = [:]
    /// Page currently listed: only the same page keeps its scroll position.
    private var listedTab: Tab?

    private static let restingHint = "Clique sur un raccourci pour le changer."
    private static let recordingHint = "Échap pour annuler, ⌫ pour enlever le raccourci."
    private let shortcutHint = SectionNote("")
    private var recorders: [ShortcutRecorderView] = []

    public init(
        preferences: PreferencesStore,
        updates: UpdateSettings? = nil,
        onRecordingShortcut: @escaping (Bool) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.preferences = preferences
        self.updates = updates
        self.onRecordingShortcut = onRecordingShortcut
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
    private func updateStage() {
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

        let scroll = NSScrollView(frame: listArea.bounds)
        scroll.autoresizingMask = [.width, .height]
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = document.frame.height > listArea.bounds.height
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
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

    private func sections(for tab: Tab) -> [NSView] {
        switch tab {
        case .general: return generalSections()
        case .shelf: return shelfSections()
        case .triggers: return triggerSections()
        case .actions: return actionSections()
        case .folders: return folderSections()
        case .updates: return updateSections()
        }
    }

    private func updateSections() -> [NSView] {
        guard let updates else { return [] }
        return [
            updates.pendingVersion() == nil
                ? button("Vérifier maintenant", symbol: "arrow.clockwise", onClick: updates.check)
                : button("Installer…", symbol: "arrow.down.circle", isMain: true, onClick: updates.check),
            toggle("Vérifier une fois par jour", "clock", updates.checksDaily()) { updates.setChecksDaily($0) },
            note("Quand une version est prête, un point rouge apparaît sur l'icône de Posa. Rien ne s'installe sans ton clic."),
            note("Posa lit la page des versions sur GitHub, rien d'autre ne sort de ton Mac.")
        ]
    }

    /// "aujourd'hui à 09:03"
    private static let checkDate: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "fr_FR")
        format.dateStyle = .medium
        format.timeStyle = .short
        format.doesRelativeDateFormatting = true
        return format
    }()

    private func generalSections() -> [NSView] {
        let preferences = preferences
        let status = SMAppService.mainApp.status
        var views: [NSView] = [
            toggle("Ouvrir Posa au démarrage du Mac", "power", status == .enabled || status == .requiresApproval) { [weak self] on in
                self?.setLaunchAtLogin(on)
            }
        ]
        if status == .requiresApproval {
            views.append(note("macOS attend ton accord : Réglages Système > Général > Ouverture."))
        }

        views += [
            choice("Icône en haut", "menubar.rectangle", MenuBarIcon.allCases, \.label, preferences.menuBarIcon) { preferences.menuBarIcon = $0 },
            choice("Nouvelle étagère", "cursorarrow", NewShelfPosition.allCases, \.label, preferences.newShelfPosition) { preferences.newShelfPosition = $0 },
            choice("Ajouter ce qui arrive", "plus", AddTarget.allCases, \.label, preferences.addTarget) { preferences.addTarget = $0 },
            toggle("Rendre une nouvelle étagère active au clavier", "keyboard", preferences.focusesNewShelf) { preferences.focusesNewShelf = $0 },
            note("Secouer la souris ouvre toujours l'étagère à côté du curseur."),
            header("Repartir de zéro"),
            button("Rétablir les réglages d'origine…", symbol: "arrow.counterclockwise") { [weak self] in
                guard Dialogs.confirm(
                    "Rétablir les réglages d'origine ?", detail: "Tes actions, dossiers surveillés, apps ignorées et raccourcis sont gardés.", button: "Rétablir"
                ) else { return }
                preferences.resetSettings()
                self?.refreshState()
            }
        ]
        return views
    }

    private func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            Dialogs.showProblem("Le démarrage automatique n'a pas changé", error.localizedDescription)
        }
        refreshState()
    }

    private func shelfSections() -> [NSView] {
        let preferences = preferences
        return [
            header("Sortir des fichiers"),
                toggle("Déplacer au lieu de copier en sortant", "arrow.right", preferences.movesOnDragOut) { preferences.movesOnDragOut = $0 },
                choice("Fermer après la sortie", "xmark", CloseAfterDragOut.allCases, \.label, preferences.closeAfterDragOut) { preferences.closeAfterDragOut = $0 },
                toggle("Convertir le texte glissé en texte simple", "textformat", preferences.usesPlainText) { preferences.usesPlainText = $0 },
            note("« Déplacer » éteint, les fichiers d'origine ne bougent jamais. Allumé, l'étagère affiche « déplacement »."),
            header("Affichage"),
                choice("Double-clic sur un fichier", "eye", DoubleClickAction.allCases, \.label, preferences.doubleClickAction) { preferences.doubleClickAction = $0 },
                choice("Tri des nouvelles étagères", "line.3.horizontal.decrease", ShelfSort.allCases, \.label, preferences.defaultSort) { preferences.defaultSort = $0 },
                toggle("Une couleur différente pour chaque nouvelle étagère", "paintpalette", preferences.colorsNewShelves) { preferences.colorsNewShelves = $0 },
                toggle("Afficher le détail en liste", "list.bullet", preferences.showsList) { preferences.showsList = $0 },
                toggle("Replier le détail en cliquant ailleurs", "rectangle.compress.vertical", preferences.collapsesOnClickOutside) { preferences.collapsesOnClickOutside = $0 },
            header("Position"),
                toggle("Coller aux bords de l'écran en déplaçant l'étagère", "arrow.right.to.line", preferences.snapsToEdges) { preferences.snapsToEdges = $0 },
                toggle("Ranger au bord en double-cliquant sur le fond", "sidebar.right", !preferences.ignoresEdgeDoubleClick) { preferences.ignoresEdgeDoubleClick = !$0 },
                toggle("Ranger au bord après le premier dépôt", "tray.and.arrow.down", preferences.docksAfterDrop) { preferences.docksAfterDrop = $0 }
        ]
    }

    private func triggerSections() -> [NSView] {
        let preferences = preferences
        showShortcutHint(Self.restingHint)

        let sensitivity = choice("Sensibilité", "dial.medium", PreferencesStore.ShakeSensitivity.allCases, \.label, preferences.shakeSensitivity, isEnabled: preferences.shakeTriggerEnabled) {
            preferences.shakeSensitivity = $0
        }

        var views: [NSView] = [
            header("En glissant un fichier"),
                toggle("Étagère d'encoche ou de haut d'écran", "macbook", preferences.notchTriggerEnabled) { preferences.notchTriggerEnabled = $0 },
                toggle("Secouer la souris ouvre une étagère", "cursorarrow.motionlines", preferences.shakeTriggerEnabled) { [weak self] in
                    preferences.shakeTriggerEnabled = $0
                    self?.refreshState()
                },
                sensitivity,
                choice("Ou une touche", "command", DragModifier.allCases, \.label, preferences.dragModifier) { preferences.dragModifier = $0 },
            note("Posa ne regarde la souris que pendant un glisser, et ne lit jamais ce que tu tapes. Aucune autorisation demandée."),
            header("Raccourcis clavier"),
        ]
        views += GlobalHotKeyManager.Action.allCases.map(shortcutRow)
        views += [shortcutHint, header("Apps où secouer ne fait rien")]

        if !preferences.ignoredApps.isEmpty {
            let appRows = preferences.ignoredApps.map { identifier in
                let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier)
                return listRow(app?.applicationName ?? identifier, icon: app.map { NSWorkspace.shared.icon(forFile: $0.path) }) { [weak self] in
                    preferences.ignoredApps.removeAll { $0 == identifier }
                    self?.refreshState()
                }
            }
            views += appRows
        }

        views.append(button("Ajouter une app…", symbol: "plus") { [weak self] in
            guard let app = Dialogs.chooseApplication("Choisis une app où Posa doit rester discret."),
                  let identifier = Bundle(url: app)?.bundleIdentifier, !preferences.ignoredApps.contains(identifier) else { return }
            preferences.ignoredApps.append(identifier)
            self?.refreshState()
        })
        return views
    }

    private func actionSections() -> [NSView] {
        let preferences = preferences
        let custom = preferences.customActions

        var available: [FileAction?] = [nil, .airDrop, .mail, .messages, .zip, .makePDF, .removeMetadata, .extractText, .resize(maxSide: 1600)]
        available += ImageFormat.allCases.map { .convert($0) } + CompressionLevel.allCases.map { .compress($0) }
        available += StitchDirection.allCases.map { .stitch($0) } + custom.map(\.action) + preferences.instantActions
        var seen = Set<FileAction?>()
        available = available.filter { seen.insert($0).inserted }

        var instantSlotRows: [NSView] = []
        for slot in 0..<PreferencesStore.maxInstantActions {
            let current = preferences.instantActions.indices.contains(slot) ? preferences.instantActions[slot] : nil
            instantSlotRows.append(choice("Goutte \(slot + 1)", current?.symbolName ?? "circle.dashed", available, { action in
                guard let action else { return "Aucune" }
                return custom.first { $0.action == action }?.name ?? action.label
            }, current) { [weak self] picked in
                var slots = preferences.instantActions.map(Optional.some)
                while slots.count <= slot { slots.append(nil) }
                slots[slot] = picked
                var kept = Set<FileAction>()
                preferences.instantActions = slots.compactMap { $0 }.filter { kept.insert($0).inserted }
                self?.refreshState()
            })
        }

        var views: [NSView] = [
            header("Actions directes"),
            note("Les gouttes de verre qui apparaissent sous une étagère vide pendant un glisser. Lâche un fichier dessus pour lancer l'action."),
        ]
        views += instantSlotRows
        views.append(header("En haut du menu"))

        if !preferences.favoriteActions.isEmpty {
            let favRows = preferences.favoriteActions.map { action in
                listRow(action.label, icon: NSImage(systemSymbolName: action.symbolName, accessibilityDescription: nil)) { [weak self] in
                    preferences.favoriteActions.removeAll { $0 == action }
                    self?.refreshState()
                }
            }
            views += favRows
        }

        let addable = available.compactMap { $0 }.filter { !preferences.favoriteActions.contains($0) }
        let favorites = NSMenu()
        for action in addable {
            favorites.addItem(ActionMenuItem(action.label) { [weak self] in
                preferences.favoriteActions.append(action)
                self?.refreshState()
            })
        }
        views.append(leading(SettingsButton("Ajouter une favorite", symbol: "plus", menu: favorites)))

        views += [
                toggle("Montrer aussi les dernières actions utilisées", "clock", !preferences.hidesRecentActions) { preferences.hidesRecentActions = !$0 },
                choice("Garder les fichiers créés", "folder", [false, true], { $0 ? (preferences.resultsFolder.map { "Dans « \($0.lastPathComponent) »" } ?? "Dans un dossier…") : "Tant que Posa est ouvert" }, preferences.resultsFolder != nil) { [weak self] keeps in
                    if keeps {
                        if let folder = Dialogs.chooseFolder("Où garder les fichiers créés par les actions ?", button: "Choisir") { preferences.resultsFolder = folder }
                    } else {
                        preferences.resultsFolder = nil
                    }
                    self?.refreshState()
                },
                toggle("Fermer l'étagère après une action réussie", "checkmark.circle", preferences.closesAfterAction) { preferences.closesAfterAction = $0 },
            header("Mes actions"),
            note("Une action avec ses réglages, prête dans le menu de l'étagère.")
        ]

        if !custom.isEmpty {
            let customRows = custom.map { action in
                listRow(action.name, icon: NSImage(systemSymbolName: action.action.symbolName, accessibilityDescription: nil), detail: action.action.label) { [weak self] in
                    preferences.customActions.removeAll { $0.id == action.id }
                    self?.refreshState()
                }
            }
            views += customRows
        }

        views += [
            newActionButton(),
            header("Scripts"),
            note("Pour les bricoleurs : chaque script exécutable de ce dossier apparaît dans « Mes actions » et reçoit les fichiers de l'étagère."),
            button("Ouvrir le dossier des scripts", symbol: "folder") {
                let library = ScriptLibrary()
                do {
                    try library.createFolder()
                    NSWorkspace.shared.open(library.folder)
                } catch {
                    Dialogs.showProblem("Ce dossier ne s'ouvre pas", error.localizedDescription)
                }
            }
        ]
        return views
    }

    private func newActionButton() -> NSView {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ make: @escaping @MainActor () -> FileAction?) {
            menu.addItem(ActionMenuItem(title) { [weak self] in
                guard let self, let action = make(),
                      let name = Dialogs.askText("Nom de l'action", value: action.label)?.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
                self.preferences.customActions.append(CustomAction(name: name.isEmpty ? action.label : name, action: action))
                self.refreshState()
            })
        }
        add("Copier vers un dossier…") { Dialogs.chooseFolder("Où copier les fichiers ?", button: "Choisir").map { .copyTo(folder: $0) } }
        add("Déplacer vers un dossier…") { Dialogs.chooseFolder("Où déplacer les fichiers ?", button: "Choisir").map { .moveTo(folder: $0) } }
        add("Ouvrir avec une app…") { Dialogs.chooseApplication("Quelle app ouvrira les fichiers ?").map { .openWith(app: $0) } }
        add("Redimensionner à une taille…") { Dialogs.askSize().map { .resize(maxSide: $0) } }
        menu.addItem(.separator())
        for format in ImageFormat.allCases { add(FileAction.convert(format).label) { .convert(format) } }
        menu.addItem(.separator())
        for level in CompressionLevel.allCases { add(FileAction.compress(level).label) { .compress(level) } }
        return leading(SettingsButton("Ajouter une action", symbol: "plus", menu: menu))
    }

    private func folderSections() -> [NSView] {
        let preferences = preferences
        var views: [NSView] = [
            header("Dossiers surveillés"),
            note("Un nouveau fichier dans un de ces dossiers ouvre une étagère toute seule. Idéal pour Téléchargements. macOS peut demander ton accord une fois.")
        ]
        if !preferences.watchedFolders.isEmpty {
            let folderRows = preferences.watchedFolders.map { folder in
                let isThere = FileManager.default.fileExists(atPath: folder.url.path)
                return listRow(
                    folder.url.lastPathComponent, icon: NSWorkspace.shared.icon(forFile: folder.url.path),
                    detail: isThere ? folder.summary : "Introuvable",
                    extra: MenuTextButton("Règles…", height: 28) { [weak self] in
                        guard let edited = Dialogs.askWatchRules(folder) else { return }
                        preferences.watchedFolders = preferences.watchedFolders.map { $0 == folder ? edited : $0 }
                        self?.refreshState()
                    }
                ) { [weak self] in
                    preferences.watchedFolders.removeAll { $0 == folder }
                    self?.refreshState()
                }
            }
            views += folderRows
        }
        views.append(button("Ajouter un dossier…", symbol: "plus") { [weak self] in
            guard let folder = Dialogs.chooseFolder("Quel dossier surveiller ?", button: "Surveiller")?.standardizedFileURL,
                  !preferences.watchedFolders.contains(where: { $0.url == folder }) else { return }
            preferences.watchedFolders.append(WatchedFolder(url: folder))
            self?.refreshState()
        })
        return views
    }

    // MARK: - Lines

    private func header(_ text: String) -> NSView { SectionHeader(text) }
    private func note(_ text: String) -> NSView { SectionNote(text) }

    private func toggle(_ title: String, _ symbol: String, _ isOn: Bool, onChange: @escaping (Bool) -> Void) -> NSView {
        let control = SettingsSwitch(label: title, isOn: isOn) { [weak self] in
            onChange($0)
            self?.updateStage()
        }
        return SettingsLine(title, symbol: symbol, trailing: [SettingsSwitchTrack(control)]) { [weak control] in control?.performClick(nil) }
    }

    private func choice<T: Equatable>(
        _ title: String, _ symbol: String, _ options: [T], _ label: (T) -> String, _ current: T, isEnabled: Bool = true, onChange: @escaping (T) -> Void
    ) -> NSView {
        let popup = SettingsPopup(label: title, titles: options.map(label), selected: options.firstIndex(of: current) ?? 0) { [weak self] in
            onChange(options[$0])
            self?.updateStage()
        }
        popup.isEnabled = isEnabled
        let arrows = NSImageView()
        arrows.image = MenuControl.symbol("chevron.up.chevron.down", size: 9)
        arrows.contentTintColor = Tokens.Color.inkSecondary
        return SettingsLine(title, symbol: symbol, trailing: [popup, arrows], isEnabled: isEnabled) { [weak popup] in popup?.performClick(nil) }
    }

    private func button(_ title: String, symbol: String, isMain: Bool = false, onClick: @escaping () -> Void) -> NSView {
        leading(SettingsButton(title, symbol: symbol, isMain: isMain, onClick: onClick))
    }

    private func leading(_ view: NSView) -> NSView {
        let row = NSStackView(views: [view, NSView()])
        row.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        return row
    }

    private func listRow(_ title: String, icon: NSImage?, detail: String = "", extra: NSView? = nil, onRemove: @escaping () -> Void) -> NSView {
        // Same quiet cross as in the menu bar popover
        let remove = ActionButton(title: "", onClick: onRemove)
        remove.isBordered = false
        remove.image = MenuControl.symbol("xmark.circle.fill", size: 14)
        remove.contentTintColor = Tokens.Color.inkSecondary
        remove.toolTip = "Retirer"
        remove.widthAnchor.constraint(equalToConstant: 24).isActive = true
        remove.heightAnchor.constraint(equalToConstant: 22).isActive = true
        remove.setAccessibilityLabel("Retirer \(title)")
        return SettingsLine(title, image: icon, detail: detail, trailing: [extra, remove].compactMap { $0 })
    }

    private func shortcutRow(for action: GlobalHotKeyManager.Action) -> NSView {
        let recorder = ShortcutRecorderView(title: action.label)
        recorder.combo = preferences.shortcut(for: action)
        recorder.onCapture = { [weak self] combo in
            self?.saveShortcut(combo, for: action) ?? false
        }
        recorder.onRecordingChanged = { [weak self] recording in
            self?.showShortcutHint(recording ? Self.recordingHint : Self.restingHint)
            self?.onRecordingShortcut(recording)
        }
        recorders.append(recorder)
        return SettingsLine(action.label, symbol: "keyboard", trailing: [recorder]) { [weak recorder] in
            guard let recorder else { return }
            if recorder.isRecording { recorder.endRecording() } else { recorder.beginRecording() }
        }
    }

    /// Returns `false` (and says why) when the shortcut cannot be used.
    private func saveShortcut(_ combo: KeyCombo?, for action: GlobalHotKeyManager.Action) -> Bool {
        if let combo {
            if let issue = combo.issue() {
                showShortcutHint(issue.message, isProblem: true)
                return false
            }
            if let other = preferences.shortcuts.first(where: { $0.key != action && $0.value == combo })?.key {
                showShortcutHint("Déjà pris par « \(other.label) ».", isProblem: true)
                return false
            }
        }
        preferences.setShortcut(combo, for: action)
        return true
    }

    private func showShortcutHint(_ text: String, isProblem: Bool = false) {
        shortcutHint.label.stringValue = text
        shortcutHint.label.textColor = isProblem ? Tokens.Color.accentActive : Tokens.Color.inkSecondary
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
private final class SectionHeader: NSStackView {
    convenience init(_ text: String) {
        let label = MenuControl.label(text, Tokens.Typography.textPrefsSection)
        label.textColor = Tokens.Color.inkPrimary
        self.init(views: [label])
        edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
    }
}

@MainActor
private final class SectionNote: NSStackView {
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
