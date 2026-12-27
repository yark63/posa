import AppKit
import ServiceManagement

/// Modern macOS sidebar preferences window (Le Galet): translucent sidebar with Optical Cobalt
/// active pill + grouped inset cards pane with SF Pro Rounded headings and Cobalt pill shortcuts.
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
            case .general: return "gearshape"
            case .shelf: return "tray.2"
            case .triggers: return "cursorarrow.motionlines"
            case .actions: return "star"
            case .folders: return "folder.badge.gearshape"
            case .updates: return "arrow.down.circle"
            }
        }
    }

    private static let sidebarWidth: CGFloat = 172
    private static let paneWidth: CGFloat = 464
    /// Same height for every page: the window never jumps under the pointer.
    private static let height: CGFloat = 560
    private static let totalWidth: CGFloat = sidebarWidth + paneWidth
    private static let paneMargin: CGFloat = 22
    private static var contentWidth: CGFloat { paneWidth - paneMargin * 2 }
    private static var cardInnerWidth: CGFloat { contentWidth - 28 }

    private let preferences: PreferencesStore
    private let updates: UpdateSettings?
    private let onRecordingShortcut: (Bool) -> Void
    private let onCloseCallback: () -> Void
    private var selectedTab: Tab = .general

    private let sidebarView = NSVisualEffectView()
    private let dividerView = HairlineDividerView()
    private let detailContainer = SettingsPaneView()
    private var sidebarButtons: [Tab: SidebarTabButton] = [:]

    private static let restingHint = "Clique sur un raccourci pour le changer."
    private static let recordingHint = "Échap pour annuler, ⌫ pour enlever le raccourci."
    private let shortcutHint = SectionNote(labelWithString: "")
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

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: Self.totalWidth, height: Self.height),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true

        super.init(window: window)
        window.delegate = self
        buildShell(in: window.contentView!)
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
        updateSidebarSelection()
        showSelectedPage()
    }

    /// Deferred, so a control is never removed while it is still handling its own click.
    public func refreshState() {
        Task { [weak self] in self?.showSelectedPage() }
    }

    /// A check just ended: the other pages stay as they are, a shortcut may be being recorded there.
    func refreshUpdates() {
        updateSidebarSelection()
        if selectedTab == .updates { refreshState() }
    }

    // MARK: - Sidebar Shell

    private func buildShell(in root: NSView) {
        sidebarView.material = Tokens.Material.prefsSidebar
        sidebarView.blendingMode = .behindWindow
        sidebarView.state = .active
        sidebarView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(sidebarView)

        dividerView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(dividerView)

        detailContainer.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(detailContainer)

        let navStack = NSStackView()
        navStack.orientation = .vertical
        navStack.alignment = .leading
        navStack.spacing = 4
        navStack.translatesAutoresizingMaskIntoConstraints = false
        sidebarView.addSubview(navStack)

        // No updates outside of a real Posa.app: no page about them either
        for tab in Tab.allCases where tab != .updates || updates != nil {
            let btn = SidebarTabButton(title: tab.label, symbolName: tab.symbolName)
            btn.onSelect = { [weak self] in self?.select(tab) }
            navStack.addArrangedSubview(btn)
            btn.widthAnchor.constraint(equalTo: navStack.widthAnchor).isActive = true
            sidebarButtons[tab] = btn
        }

        NSLayoutConstraint.activate([
            sidebarView.topAnchor.constraint(equalTo: root.topAnchor),
            sidebarView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sidebarView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sidebarView.widthAnchor.constraint(equalToConstant: Self.sidebarWidth),

            // Respect macOS 78 × 38 pt traffic-light safe zone at top-left
            navStack.topAnchor.constraint(equalTo: sidebarView.topAnchor, constant: 46),
            navStack.leadingAnchor.constraint(equalTo: sidebarView.leadingAnchor, constant: 10),
            navStack.trailingAnchor.constraint(equalTo: sidebarView.trailingAnchor, constant: -10),

            dividerView.topAnchor.constraint(equalTo: root.topAnchor),
            dividerView.leadingAnchor.constraint(equalTo: sidebarView.trailingAnchor),
            dividerView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            dividerView.widthAnchor.constraint(equalToConstant: 1),

            detailContainer.topAnchor.constraint(equalTo: root.topAnchor),
            detailContainer.leadingAnchor.constraint(equalTo: dividerView.trailingAnchor),
            detailContainer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            detailContainer.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])

        updateSidebarSelection()
    }

    private func updateSidebarSelection() {
        for (tab, button) in sidebarButtons {
            button.isSelected = (tab == selectedTab)
            // The open page already says it, and red does not read on cobalt
            button.showsBadge = tab == .updates && tab != selectedTab && updates?.pendingVersion() != nil
        }
    }

    // MARK: - Pages

    private func showSelectedPage() {
        guard let window else { return }
        stopRecording()
        recorders = []

        let scrolled = (detailContainer.subviews.first as? NSScrollView)?.contentView.bounds.origin ?? .zero
        detailContainer.subviews.forEach { $0.removeFromSuperview() }

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false

        let pageTitle = NSTextField(labelWithString: selectedTab.label)
        pageTitle.font = Tokens.Typography.textPrefsTitle
        pageTitle.textColor = Tokens.Color.inkPrimary
        stack.addArrangedSubview(pageTitle)
        stack.setCustomSpacing(16, after: pageTitle)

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
            stack.topAnchor.constraint(equalTo: document.topAnchor, constant: 24),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: Self.paneMargin),
            stack.widthAnchor.constraint(equalToConstant: Self.contentWidth)
        ])

        let contentHeight = ceil(stack.fittingSize.height) + 48
        let targetHeight = Self.height
        document.setFrameSize(NSSize(width: Self.paneWidth, height: max(contentHeight, targetHeight)))

        let scroll = NSScrollView(frame: detailContainer.bounds)
        scroll.autoresizingMask = [.width, .height]
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = contentHeight > targetHeight
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.verticalScrollElasticity = .automatic
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = document
        detailContainer.addSubview(scroll)

        window.title = selectedTab.label
        var frame = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: Self.totalWidth, height: targetHeight))
        frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
        if let visible = (window.screen ?? .main)?.visibleFrame {
            frame.size.height = min(frame.height, visible.height - 24)
            frame.origin.y = min(max(window.frame.maxY - frame.height, visible.minY), visible.maxY - frame.height)
        }
        window.setFrame(frame, display: true)
        scroll.contentView.scroll(to: scrolled)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// A title belongs to what follows it, a note to what precedes it.
    private static func spacing(from previous: NSView, to next: NSView) -> CGFloat {
        if next is SectionHeader { return 24 }
        if previous is SectionHeader || next is SectionNote { return 8 }
        return 12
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
        let pending = updates.pendingVersion()
        let checked = updates.lastCheck().map { "Dernière vérification : \(Self.checkDate.string(from: $0))." } ?? "Pas encore vérifié."
        let state = pending.map {
            statusRow("Posa \($0) est disponible", "Tu utilises la \(updates.version).", button: "Installer…", isMain: true, onClick: updates.check)
        } ?? statusRow("Posa \(updates.version)", checked, button: "Vérifier maintenant", isMain: false, onClick: updates.check)

        return [
            card([state]),
            card([toggle("Vérifier une fois par jour", updates.checksDaily()) { updates.setChecksDaily($0) }]),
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

    /// Two lines on the left, one button on the right.
    private func statusRow(_ title: String, _ detail: String, button action: String, isMain: Bool, onClick: @escaping () -> Void) -> NSView {
        let name = NSTextField(labelWithString: title)
        name.font = .systemFont(ofSize: 12.5, weight: .semibold)
        name.textColor = Tokens.Color.inkPrimary
        let info = NSTextField(labelWithString: detail)
        info.font = .systemFont(ofSize: 11.5)
        info.textColor = Tokens.Color.inkSecondary
        for label in [name, info] {
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let text = NSStackView(views: [name, info])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        let control = ActionButton(title: action, onClick: onClick)
        if isMain {
            control.bezelColor = Tokens.Color.actionFill
            control.keyEquivalent = "\r"
        }
        let row = NSStackView(views: [text, NSView(), control])
        row.orientation = .horizontal
        row.alignment = .centerY
        return row
    }

    private func generalSections() -> [NSView] {
        let preferences = preferences
        let status = SMAppService.mainApp.status
        var startupRows: [NSView] = [
            toggle("Ouvrir Posa au démarrage du Mac", status == .enabled || status == .requiresApproval) { [weak self] on in
                self?.setLaunchAtLogin(on)
            }
        ]
        if status == .requiresApproval {
            startupRows.append(note("macOS attend ton accord : Réglages Système > Général > Ouverture.", inCard: true))
        }

        let behaviorCard = card([
            choice("Icône en haut", MenuBarIcon.allCases, \.label, preferences.menuBarIcon) { preferences.menuBarIcon = $0 },
            choice("Nouvelle étagère", NewShelfPosition.allCases, \.label, preferences.newShelfPosition) { preferences.newShelfPosition = $0 },
            choice("Ajouter ce qui arrive", AddTarget.allCases, \.label, preferences.addTarget) { preferences.addTarget = $0 },
            toggle("Rendre une nouvelle étagère active au clavier", preferences.focusesNewShelf) { preferences.focusesNewShelf = $0 }
        ])

        return [
            card(startupRows),
            behaviorCard,
            note("Secouer la souris ouvre toujours l'étagère sous le curseur."),
            header("Repartir de zéro"),
            button("Rétablir les réglages d'origine…") { [weak self] in
                guard Dialogs.confirm(
                    "Rétablir les réglages d'origine ?", detail: "Tes actions, dossiers surveillés, apps ignorées et raccourcis sont gardés.", button: "Rétablir"
                ) else { return }
                preferences.resetSettings()
                self?.refreshState()
            }
        ]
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
            card([
                toggle("Déplacer au lieu de copier en sortant", preferences.movesOnDragOut) { preferences.movesOnDragOut = $0 },
                choice("Fermer après la sortie", CloseAfterDragOut.allCases, \.label, preferences.closeAfterDragOut) { preferences.closeAfterDragOut = $0 },
                toggle("Convertir le texte glissé en texte simple", preferences.usesPlainText) { preferences.usesPlainText = $0 }
            ]),
            note("« Déplacer » éteint, les fichiers d'origine ne bougent jamais. Allumé, l'étagère affiche « déplacement »."),
            header("Affichage"),
            card([
                choice("Double-clic sur un fichier", DoubleClickAction.allCases, \.label, preferences.doubleClickAction) { preferences.doubleClickAction = $0 },
                choice("Tri des nouvelles étagères", ShelfSort.allCases, \.label, preferences.defaultSort) { preferences.defaultSort = $0 },
                toggle("Une couleur différente pour chaque nouvelle étagère", preferences.colorsNewShelves) { preferences.colorsNewShelves = $0 },
                toggle("Afficher le détail en liste", preferences.showsList) { preferences.showsList = $0 },
                toggle("Replier le détail en cliquant ailleurs", preferences.collapsesOnClickOutside) { preferences.collapsesOnClickOutside = $0 }
            ]),
            header("Position"),
            card([
                toggle("Coller aux bords de l'écran en déplaçant l'étagère", preferences.snapsToEdges) { preferences.snapsToEdges = $0 },
                toggle("Ranger au bord en double-cliquant sur le fond", !preferences.ignoresEdgeDoubleClick) { preferences.ignoresEdgeDoubleClick = !$0 },
                toggle("Ranger au bord après le premier dépôt", preferences.docksAfterDrop) { preferences.docksAfterDrop = $0 }
            ])
        ]
    }

    private func triggerSections() -> [NSView] {
        let preferences = preferences
        shortcutHint.font = .systemFont(ofSize: 11.5)
        showShortcutHint(Self.restingHint)

        let sensitivity = choice("Sensibilité", PreferencesStore.ShakeSensitivity.allCases, \.label, preferences.shakeSensitivity) {
            preferences.shakeSensitivity = $0
        }
        setEnabled(preferences.shakeTriggerEnabled, in: sensitivity)

        var views: [NSView] = [
            header("En glissant un fichier"),
            card([
                toggle("Étagère d'encoche ou de haut d'écran", preferences.notchTriggerEnabled) { preferences.notchTriggerEnabled = $0 },
                toggle("Secouer la souris ouvre une étagère", preferences.shakeTriggerEnabled) { [weak self] in
                    preferences.shakeTriggerEnabled = $0
                    self?.refreshState()
                },
                sensitivity,
                choice("Ou une touche", DragModifier.allCases, \.label, preferences.dragModifier) { preferences.dragModifier = $0 }
            ]),
            note("Posa ne regarde la souris que pendant un glisser, et ne lit jamais ce que tu tapes. Aucune autorisation demandée."),
            header("Raccourcis clavier"),
            card(GlobalHotKeyManager.Action.allCases.map(shortcutRow)),
            shortcutHint,
            header("Apps où secouer ne fait rien")
        ]

        if !preferences.ignoredApps.isEmpty {
            let appRows = preferences.ignoredApps.map { identifier in
                let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier)
                return listRow(app?.applicationName ?? identifier, icon: app.map { NSWorkspace.shared.icon(forFile: $0.path) }) { [weak self] in
                    preferences.ignoredApps.removeAll { $0 == identifier }
                    self?.refreshState()
                }
            }
            views.append(card(appRows))
        }

        views.append(button("Ajouter une app…") { [weak self] in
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
            instantSlotRows.append(choice("Goutte \(slot + 1)", droplet: current?.symbolName ?? "plus", available, { action in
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
            card(instantSlotRows),
            header("En haut du menu")
        ]

        if !preferences.favoriteActions.isEmpty {
            let favRows = preferences.favoriteActions.map { action in
                listRow(action.label, icon: NSImage(systemSymbolName: action.symbolName, accessibilityDescription: nil)) { [weak self] in
                    preferences.favoriteActions.removeAll { $0 == action }
                    self?.refreshState()
                }
            }
            views.append(card(favRows))
        }

        let addable = available.compactMap { $0 }.filter { !preferences.favoriteActions.contains($0) }
        let favorites = NSPopUpButton(frame: .zero, pullsDown: true)
        favorites.addItem(withTitle: "Ajouter une favorite")
        for action in addable {
            favorites.menu?.addItem(ActionMenuItem(action.label) { [weak self] in
                preferences.favoriteActions.append(action)
                self?.refreshState()
            })
        }
        favorites.sizeToFit()
        views.append(leading(favorites))

        views += [
            card([
                toggle("Montrer aussi les dernières actions utilisées", !preferences.hidesRecentActions) { preferences.hidesRecentActions = !$0 },
                choice("Garder les fichiers créés", [false, true], { $0 ? (preferences.resultsFolder.map { "Dans « \($0.lastPathComponent) »" } ?? "Dans un dossier…") : "Tant que Posa est ouvert" }, preferences.resultsFolder != nil) { [weak self] keeps in
                    if keeps {
                        if let folder = Dialogs.chooseFolder("Où garder les fichiers créés par les actions ?", button: "Choisir") { preferences.resultsFolder = folder }
                    } else {
                        preferences.resultsFolder = nil
                    }
                    self?.refreshState()
                },
                toggle("Fermer l'étagère après une action réussie", preferences.closesAfterAction) { preferences.closesAfterAction = $0 }
            ]),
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
            views.append(card(customRows))
        }

        views += [
            newActionButton(),
            header("Scripts"),
            note("Pour les bricoleurs : chaque script exécutable de ce dossier apparaît dans « Mes actions » et reçoit les fichiers de l'étagère."),
            button("Ouvrir le dossier des scripts") {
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
        let popup = NSPopUpButton(frame: .zero, pullsDown: true)
        popup.addItem(withTitle: "Ajouter une action")
        let menu = popup.menu!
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
        popup.sizeToFit()
        return leading(popup)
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
                    extra: ActionButton(title: "Règles…") { [weak self] in
                        guard let edited = Dialogs.askWatchRules(folder) else { return }
                        preferences.watchedFolders = preferences.watchedFolders.map { $0 == folder ? edited : $0 }
                        self?.refreshState()
                    }
                ) { [weak self] in
                    preferences.watchedFolders.removeAll { $0 == folder }
                    self?.refreshState()
                }
            }
            views.append(card(folderRows))
        } else {
            views.append(card([emptyRow("folder", "Aucun dossier surveillé pour l'instant")]))
        }
        views.append(button("Ajouter un dossier…") { [weak self] in
            guard let folder = Dialogs.chooseFolder("Quel dossier surveiller ?", button: "Surveiller")?.standardizedFileURL,
                  !preferences.watchedFolders.contains(where: { $0.url == folder }) else { return }
            preferences.watchedFolders.append(WatchedFolder(url: folder))
            self?.refreshState()
        })
        return views
    }

    // MARK: - Grouped Inset Card & Rows

    private func card(_ rows: [NSView]) -> NSView {
        SettingsCardView(rows: rows)
    }

    private func header(_ text: String) -> NSView {
        let label = SectionHeader(labelWithString: text)
        label.font = Tokens.Typography.textPrefsSection
        label.textColor = Tokens.Color.inkPrimary
        return label
    }

    private func note(_ text: String, inCard: Bool = false) -> NSView {
        let label = SectionNote(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 11.5)
        label.textColor = Tokens.Color.inkSecondary
        label.preferredMaxLayoutWidth = inCard ? Self.cardInnerWidth : Self.contentWidth
        return label
    }

    private func toggle(_ title: String, _ isOn: Bool, onChange: @escaping (Bool) -> Void) -> NSView {
        SettingsSwitchRow(title: title, isOn: isOn, onChange: onChange)
    }

    private func button(_ title: String, onClick: @escaping () -> Void) -> NSView {
        leading(ActionButton(title: title, onClick: onClick))
    }

    private func leading(_ view: NSView) -> NSView {
        let row = NSStackView(views: [view, NSView()])
        row.orientation = .horizontal
        return row
    }

    private func choice<T: Equatable>(
        _ title: String, droplet: String? = nil, _ options: [T], _ label: (T) -> String, _ current: T, onChange: @escaping (T) -> Void
    ) -> NSView {
        let text = NSTextField(labelWithString: title)
        text.font = .systemFont(ofSize: 12.5)
        text.textColor = Tokens.Color.inkPrimary
        let popup = ActionPopup(titles: options.map(label), selected: options.firstIndex(of: current) ?? 0) { onChange(options[$0]) }
        popup.widthAnchor.constraint(equalToConstant: 208).isActive = true
        popup.setAccessibilityLabel(title)
        let row = NSStackView(views: [droplet.map(DropletBadge.init(symbolName:)), text, NSView(), popup].compactMap { $0 })
        row.orientation = .horizontal
        row.alignment = .centerY
        return row
    }

    private func emptyRow(_ symbolName: String, _ text: String) -> NSView {
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        icon.contentTintColor = Tokens.Color.inkSecondary
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 12.5)
        label.textColor = Tokens.Color.inkSecondary
        let row = NSStackView(views: [icon, label, NSView()])
        row.heightAnchor.constraint(equalToConstant: 22).isActive = true
        return row
    }

    private func setEnabled(_ enabled: Bool, in row: NSView) {
        for case let control as NSControl in row.subviews { control.isEnabled = enabled }
    }

    private func listRow(_ title: String, icon: NSImage?, detail: String = "", extra: NSButton? = nil, onRemove: @escaping () -> Void) -> NSView {
        let image = NSImageView()
        image.image = icon
        image.imageScaling = .scaleProportionallyDown
        image.widthAnchor.constraint(equalToConstant: 18).isActive = true
        image.heightAnchor.constraint(equalToConstant: 18).isActive = true
        let name = NSTextField(labelWithString: title)
        name.font = .systemFont(ofSize: 12.5)
        name.lineBreakMode = .byTruncatingMiddle
        let info = NSTextField(labelWithString: detail)
        info.font = .systemFont(ofSize: 11.5)
        info.textColor = Tokens.Color.inkSecondary
        info.lineBreakMode = .byTruncatingMiddle
        for label in [name, info] { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        // Same quiet cross as in the menu bar popover
        let remove = ActionButton(title: "", onClick: onRemove)
        remove.isBordered = false
        remove.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        remove.contentTintColor = Tokens.Color.inkSecondary
        remove.toolTip = "Retirer"
        remove.widthAnchor.constraint(equalToConstant: 24).isActive = true
        remove.heightAnchor.constraint(equalToConstant: 22).isActive = true
        remove.setAccessibilityLabel("Retirer \(title)")
        extra?.controlSize = .small
        let row = NSStackView(views: [image, name, info, NSView()] + [extra, remove].compactMap { $0 })
        row.orientation = .horizontal
        row.alignment = .centerY
        return row
    }

    private func shortcutRow(for action: GlobalHotKeyManager.Action) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.heightAnchor.constraint(equalToConstant: 24).isActive = true

        let titleField = NSTextField(labelWithString: action.label)
        titleField.font = NSFont.systemFont(ofSize: 12.5)
        titleField.textColor = Tokens.Color.inkPrimary
        titleField.translatesAutoresizingMaskIntoConstraints = false

        let recorder = ShortcutRecorderView(title: action.label)
        recorder.combo = preferences.shortcut(for: action)
        recorder.onCapture = { [weak self] combo in
            self?.saveShortcut(combo, for: action) ?? false
        }
        recorder.onRecordingChanged = { [weak self] recording in
            if recording { self?.showShortcutHint(Self.recordingHint) } else { self?.showShortcutHint(Self.restingHint) }
            self?.onRecordingShortcut(recording)
        }
        recorders.append(recorder)

        row.addSubview(titleField)
        row.addSubview(recorder)

        NSLayoutConstraint.activate([
            titleField.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            titleField.centerYAnchor.constraint(equalTo: row.centerYAnchor),

            recorder.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            recorder.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])
        return row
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
        shortcutHint.stringValue = text
        shortcutHint.textColor = isProblem ? Tokens.Color.accentActive : Tokens.Color.inkSecondary
    }

    private func stopRecording() {
        recorders.forEach { $0.endRecording() }
    }

    public func windowDidResignKey(_ notification: Notification) {
        stopRecording()
    }

    public func windowWillClose(_ notification: Notification) {
        stopRecording()
        onCloseCallback()
    }
}

// MARK: - Modern macOS Sidebar & Grouped Card Subviews

@MainActor
private final class SidebarTabButton: NSView {
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    private let badge = UpdateBadge()
    var isSelected = false { didSet { applyColors() } }
    var showsBadge = false {
        didSet {
            badge.isHidden = !showsBadge
            setAccessibilityLabel(showsBadge ? "\(label.stringValue), version disponible" : label.stringValue)
        }
    }
    var onSelect: (() -> Void)?

    init(title: String, symbolName: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        heightAnchor.constraint(equalToConstant: 30).isActive = true

        iconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: title)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        iconView.translatesAutoresizingMaskIntoConstraints = false

        label.stringValue = title
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.translatesAutoresizingMaskIntoConstraints = false

        badge.isHidden = true
        addSubview(iconView)
        addSubview(label)
        addSubview(badge)

        NSLayoutConstraint.activate([
            badge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            badge.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 18),

            label.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 7),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true; applyColors() }
    override func mouseExited(with event: NSEvent) { isHovered = false; applyColors() }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func mouseDown(with event: NSEvent) { onSelect?() }
    override func accessibilityPerformPress() -> Bool { onSelect?(); return true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isSelected {
                layer?.backgroundColor = Tokens.Color.accentActive.cgColor
                iconView.contentTintColor = .white
                label.textColor = .white
                label.font = .systemFont(ofSize: 13, weight: .semibold)
            } else {
                layer?.backgroundColor = isHovered ? Tokens.Color.iconButtonHover.cgColor : NSColor.clear.cgColor
                iconView.contentTintColor = Tokens.Color.inkSecondary
                label.textColor = Tokens.Color.inkPrimary
                label.font = .systemFont(ofSize: 13, weight: .medium)
            }
        }
    }
}

private final class SectionHeader: NSTextField {}
private final class SectionNote: NSTextField {}

/// Ground of Settings and the guide.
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

/// The glass droplet as it appears under the pebble, with the symbol of its action.
@MainActor
private final class DropletBadge: NSView {
    init(symbolName: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
        icon.contentTintColor = Tokens.Color.accentActive
        icon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 24),
            heightAnchor.constraint(equalToConstant: 24),
            icon.centerXAnchor.constraint(equalTo: centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        applyColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); applyColor() }

    private func applyColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Tokens.Color.accentActiveSurface.cgColor
        }
    }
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

private final class HairlineDividerView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        applyColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColor()
    }

    private func applyColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Tokens.Color.prefsCardBorder.cgColor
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

@MainActor
private final class ActionPopup: NSPopUpButton {
    private var onPick: ((Int) -> Void)?

    convenience init(titles: [String], selected: Int, onPick: @escaping (Int) -> Void) {
        self.init(frame: .zero, pullsDown: false)
        // Built item by item: `addItems(withTitles:)` would drop duplicate names
        titles.forEach { menu?.addItem(NSMenuItem(title: $0, action: nil, keyEquivalent: "")) }
        selectItem(at: selected)
        target = self
        action = #selector(picked)
        self.onPick = onPick
    }

    @objc private func picked() { onPick?(indexOfSelectedItem) }
}
