import AppKit
import ServiceManagement

// MARK: - Settings Pages & Line Builders

@MainActor
extension PreferencesWindowController {
    func sections(for tab: Tab) -> [NSView] {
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
    static let checkDate: DateFormatter = {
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
        showRestingShortcutHint()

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

        enum ResultsFolderChoice: Equatable {
            case temporary
            case current
            case chooseOther
        }
        let hasResultsFolder = preferences.resultsFolder != nil
        let folderOptions: [ResultsFolderChoice] = hasResultsFolder
            ? [.temporary, .current, .chooseOther]
            : [.temporary, .chooseOther]
        let currentFolderChoice: ResultsFolderChoice = hasResultsFolder ? .current : .temporary

        views += [
                toggle("Montrer aussi les dernières actions utilisées", "clock", !preferences.hidesRecentActions) { preferences.hidesRecentActions = !$0 },
                choice("Garder les fichiers créés", "folder", folderOptions, { option in
                    switch option {
                    case .temporary: return "Tant que Posa est ouvert"
                    case .current: return preferences.resultsFolder.map { "Dans « \($0.lastPathComponent) »" } ?? "Dans un dossier…"
                    case .chooseOther: return hasResultsFolder ? "Autre dossier…" : "Dans un dossier…"
                    }
                }, currentFolderChoice) { [weak self] picked in
                    switch picked {
                    case .temporary:
                        preferences.resultsFolder = nil
                    case .current:
                        break
                    case .chooseOther:
                        if let folder = Dialogs.chooseFolder("Où garder les fichiers créés par les actions ?", button: "Choisir") {
                            preferences.resultsFolder = folder
                        }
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
            self?.onRecordingShortcut(recording)
            // After the shortcuts are active again: only then is a refusal known
            if recording { self?.showShortcutHint(Self.recordingHint) } else { self?.showRestingShortcutHint() }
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

    private func showRestingShortcutHint() {
        let taken = takenShortcuts()
        guard let action = GlobalHotKeyManager.Action.allCases.first(where: taken.contains), let combo = preferences.shortcut(for: action) else {
            return showShortcutHint(Self.restingHint)
        }
        showShortcutHint("\(combo.displayString) (\(action.label)) est déjà utilisé par une autre app. Choisis-en un autre.", isProblem: true)
    }

    private func showShortcutHint(_ text: String, isProblem: Bool = false) {
        shortcutHint.label.stringValue = text
        shortcutHint.label.textColor = isProblem ? Tokens.Color.accentActive : Tokens.Color.inkSecondary
    }

}
