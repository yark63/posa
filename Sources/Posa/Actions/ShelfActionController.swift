import AppKit
import UniformTypeIdentifiers

/// Runs what the user picks in a shelf menu, and reports the result on that shelf.
@MainActor
final class ShelfActionController {
    private let store: ShelfStore
    private let preferences: PreferencesStore
    private let scripts = ScriptLibrary()
    private var sharePicker: NSSharingServicePicker?

    var panelProvider: ((UUID) -> FloatingShelfPanel?)?
    /// Files created by an action, to show beside the shelf they come from, or in place of its content.
    var onResults: ((_ items: [ShelfItem], _ shelfID: UUID, _ replacesContent: Bool) -> Void)?
    /// Part of a shelf leaves for a shelf of its own.
    var onSplit: ((_ items: [ShelfItem], _ shelfID: UUID) -> Void)?
    var onDockRequested: ((UUID) -> Void)?
    var onPasteRequested: ((UUID) -> Void)?
    var onExpandRequested: ((UUID) -> Void)?
    var onOpenPreferences: (() -> Void)?

    private static let maxApps = 12
    private static let maxSilentOpen = 8
    private static let maxTextBytes = 5_000_000
    private static let sizes = [2400, 1600, 1080, 800]

    init(store: ShelfStore, preferences: PreferencesStore) {
        self.store = store
        self.preferences = preferences
    }

    // MARK: - Menu

    // Pages of the palette. The right-click menu below keeps everything in one place.

    /// The usual conversions first, one click each.
    func paletteImages(for shelfID: UUID, items: [ShelfItem]) -> [NSMenuItem] {
        let count = items.compactMap(\.fileURL).filter(FileActionRunner.isImage).count
        let all = imageEntries(shelfID, items, count: count)
        func named(_ title: String) -> [NSMenuItem] { all.filter { $0.title == title } }
        let resize = named("Redimensionner")
        resize.forEach { $0.title = "Réduire la taille" }
        let formats: [NSMenuItem] = [ImageFormat.heic, .tiff].map { entry(.convert($0), shelfID, items) }
        return [.convert(.jpeg), .convert(.png)].map { entry($0, shelfID, items) } + resize
            + [FileAction.makePDF, .extractText].map { entry($0, shelfID, items) }
            + [.separator()] + named("Compresser") + named("Assembler")
            + [.submenu("Autres formats", symbol: FileAction.convert(.heic).symbolName, items: formats), entry(.removeMetadata, shelfID, items)]
    }

    func paletteOthers(for shelfID: UUID, items: [ShelfItem], sharePoint: @escaping () -> (NSView, NSRect)?) -> [NSMenuItem] {
        guard let shelf = store.shelf(id: shelfID) else { return [] }
        let urls = items.compactMap(\.fileURL)
        let shares: [NSMenuItem] = [.mail, .messages].map { entry($0, shelfID, items) } + [
            ActionMenuItem("Autres partages…", symbol: "square.and.arrow.up") { [weak self] in
                guard let (view, rect) = sharePoint() else { return }
                let picker = NSSharingServicePicker(items: items.map(\.shareableObject))
                self?.sharePicker = picker
                picker.show(relativeTo: rect, of: view, preferredEdge: .minY)
            }
        ]
        // Preview, copy, ZIP and images are already on the first page
        let elsewhere = ["Coup d'œil", "Copier", "Copier les \(items.count) éléments", "Copier vers…", FileAction.zip.label, "Images", "Mes actions"]
        func rest(_ entries: [NSMenuItem]) -> [NSMenuItem] { entries.filter { !elsewhere.contains($0.title) } }
        let mine = LazyMenu { [weak self] in
            guard let self else { return [] }
            let recent = self.recentEntries(shelfID, items)
            return recent + (recent.isEmpty ? [] : [.separator()]) + self.customEntries(shelfID, items, urls)
        }
        let groups: [[NSMenuItem]] = [
            selectionEntries(shelf, items),
            rest(openEntries(shelfID, items)),
            [.submenu("Partager", symbol: "square.and.arrow.up", items: shares), .submenu("Mes actions et récentes", symbol: "star", menu: mine)],
            rest(copyEntries(shelfID, items)),
            rest(fileEntries(shelfID, items))
        ]
        return Array(groups.filter { !$0.isEmpty }.joined(separator: [.separator()]))
    }

    /// What the color dots and the copy or move switch of the same page do not cover.
    func paletteOptions(for shelfID: UUID) -> [NSMenuItem] {
        guard let shelf = store.shelf(id: shelfID) else { return [] }
        let store = store
        return [
            renameEntry(shelf),
            sortEntry(shelf),
            .submenu("Règles de sortie", symbol: "slider.horizontal.3", items: ownRuleEntries(shelf)),
            ActionMenuItem("Garder sur ce bureau", symbol: "macwindow", isOn: shelf.staysOnOneSpace) { store.setStaysOnOneSpace(!shelf.staysOnOneSpace, for: shelfID) }
        ]
    }

    private func renameEntry(_ shelf: Shelf) -> NSMenuItem {
        let store = store
        return ActionMenuItem("Nommer l'étagère…", symbol: "character.cursor.ibeam") {
            guard let name = Dialogs.askText(
                "Nom de l'étagère", detail: "Laisse vide pour revenir au nom automatique.", value: shelf.customName ?? ""
            ) else { return }
            store.rename(shelf.id, to: name)
        }
    }

    private func sortEntry(_ shelf: Shelf) -> NSMenuItem {
        let store = store
        return .submenu("Trier par", symbol: "arrow.up.arrow.down", items: ShelfSort.allCases.map { order in
            ActionMenuItem(order.label, isOn: shelf.sortOrder == order) { store.sort(shelf.id, by: order) }
        })
    }

    func copyToChosenFolder(_ items: [ShelfItem], shelfID: UUID) {
        guard let folder = Dialogs.chooseFolder("Où copier ces fichiers ?", button: "Copier ici") else { return }
        perform(.copyTo(folder: folder), on: items, shelfID: shelfID)
    }

    func copyPaths(_ items: [ShelfItem], shelfID: UUID) {
        let lines = items.compactMap { item -> String? in
            if case .webURL(let url, _) = item.kind { return url.absoluteString }
            return item.fileURL?.path
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        say(lines.count == 1 ? "Chemin copié" : "Chemins copiés", shelfID: shelfID)
    }

    /// `items` is what the actions apply to: a selection, or the whole shelf.
    func menu(for shelfID: UUID, items: [ShelfItem]) -> NSMenu? {
        guard let shelf = store.shelf(id: shelfID) else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        func section(_ entries: [NSMenuItem]) {
            guard !entries.isEmpty else { return }
            if menu.numberOfItems > 0 { menu.addItem(.separator()) }
            entries.forEach(menu.addItem)
        }
        if shelf.presentation == .notch {
            section([ActionMenuItem("Ouvrir en étagère flottante", symbol: "macwindow") { [weak self] in self?.onExpandRequested?(shelfID) }])
        }
        if !items.isEmpty {
            section(recentEntries(shelfID, items))
            section(openEntries(shelfID, items))
            section(shareEntries(shelfID, items))
        }
        section(copyEntries(shelfID, items))
        section(fileEntries(shelfID, items))
        section(selectionEntries(shelf, items))
        section(settingsEntries(shelf))
        section(closingEntries(shelf))
        return menu
    }

    /// The last actions used, one click away.
    private func recentEntries(_ shelfID: UUID, _ items: [ShelfItem]) -> [NSMenuItem] {
        let urls = items.compactMap(\.fileURL)
        func usable(_ actions: [FileAction]) -> [FileAction] {
            actions.filter { !$0.needsImages || urls.contains(where: FileActionRunner.isImage) }
        }
        let favorites = usable(preferences.favoriteActions)
        let recent = preferences.hidesRecentActions ? [] : usable(preferences.recentActions).filter { !favorites.contains($0) }
        var entries: [NSMenuItem] = []
        if !favorites.isEmpty { entries += [.sectionHeader(title: "Favorites")] + favorites.map { entry($0, shelfID, items) } }
        if !recent.isEmpty { entries += [.sectionHeader(title: "Récentes")] + recent.map { entry($0, shelfID, items) } }
        return entries
    }

    /// Only for a part of the shelf: the whole shelf has "Vider" instead.
    private func selectionEntries(_ shelf: Shelf, _ items: [ShelfItem]) -> [NSMenuItem] {
        guard !items.isEmpty, items.count < shelf.items.count else { return [] }
        let store = store
        return [
            ActionMenuItem("Mettre dans une nouvelle étagère", symbol: "rectangle.stack.badge.plus") { [weak self] in self?.onSplit?(items, shelf.id) },
            ActionMenuItem("Retirer de l'étagère", symbol: "minus.circle") { items.forEach { store.removeItem($0.id, from: shelf.id) } }
        ]
    }

    private func openEntries(_ shelfID: UUID, _ items: [ShelfItem]) -> [NSMenuItem] {
        let urls = items.compactMap(\.fileURL)
        guard !urls.isEmpty else {
            return [ActionMenuItem("Ouvrir", symbol: "arrow.up.forward.app") { [weak self] in items.forEach { self?.open($0) } }]
        }
        return [
            ActionMenuItem("Ouvrir", symbol: "arrow.up.right.square") { [weak self] in self?.openAll(items) },
            ActionMenuItem("Coup d'œil", symbol: "eye", key: " ", modifiers: []) {
                QuickLookCoordinator.shared.togglePreview(items: items)
            },
            .submenu("Ouvrir avec", symbol: "arrow.up.forward.app", menu: LazyMenu { [weak self] in
                self?.applicationEntries(shelfID, items, urls) ?? []
            }),
            ActionMenuItem("Afficher dans le Finder", symbol: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting(urls)
            }
        ]
    }

    private func applicationEntries(_ shelfID: UUID, _ items: [ShelfItem], _ urls: [URL]) -> [NSMenuItem] {
        let preferred = NSWorkspace.shared.urlForApplication(toOpen: urls[0])
        var seen = Set<String>()
        let others = NSWorkspace.shared.urlsForApplications(toOpen: urls[0]).filter { $0 != preferred }
            .sorted { $0.applicationName.localizedStandardCompare($1.applicationName) == .orderedAscending }
        var entries: [NSMenuItem] = ([preferred].compactMap { $0 } + others)
            .filter { seen.insert($0.lastPathComponent).inserted }
            .prefix(Self.maxApps)
            .map { app in
                let item = ActionMenuItem(app.applicationName) { [weak self] in
                    self?.perform(.openWith(app: app), on: items, shelfID: shelfID)
                }
                let icon = NSWorkspace.shared.icon(forFile: app.path)
                icon.size = NSSize(width: 16, height: 16)
                item.image = icon
                return item
            }
        if !entries.isEmpty { entries.append(.separator()) }
        entries.append(ActionMenuItem("Autre app…") { [weak self] in
            guard let app = Dialogs.chooseApplication("Choisis l'app qui ouvrira ces fichiers.") else { return }
            self?.perform(.openWith(app: app), on: items, shelfID: shelfID)
        })
        return entries
    }

    private func shareEntries(_ shelfID: UUID, _ items: [ShelfItem]) -> [NSMenuItem] {
        let picker = NSSharingServicePicker(items: items.map(\.shareableObject))
        sharePicker = picker
        let others = picker.standardShareMenuItem
        others.title = "Autres partages"
        return [.airDrop, .mail, .messages].map { entry($0, shelfID, items) } + [others]
    }

    private func copyEntries(_ shelfID: UUID, _ items: [ShelfItem]) -> [NSMenuItem] {
        var entries: [NSMenuItem] = [
            ActionMenuItem("Ajouter du presse-papiers", symbol: "doc.on.clipboard", key: "v") { [weak self] in self?.onPasteRequested?(shelfID) }
        ]
        guard !items.isEmpty else { return entries }
        entries.append(ActionMenuItem(items.count == 1 ? "Copier" : "Copier les \(items.count) éléments", symbol: "doc.on.doc", key: "c") { [weak self] in
            self?.copy(items, shelfID: shelfID)
        })
        entries.append(ActionMenuItem(items.count == 1 ? "Copier le chemin" : "Copier les chemins", symbol: "link") { [weak self] in
            self?.copyPaths(items, shelfID: shelfID)
        })
        if items.contains(where: Self.holdsText) {
            entries.append(ActionMenuItem("Copier le contenu du texte", symbol: "text.quote") { [weak self] in
                self?.copyText(items, shelfID: shelfID)
            })
        }
        return entries
    }

    private func fileEntries(_ shelfID: UUID, _ items: [ShelfItem]) -> [NSMenuItem] {
        let urls = items.compactMap(\.fileURL)
        guard !urls.isEmpty else { return [] }
        let owned = Self.realFiles(items)
        var entries: [NSMenuItem] = [
            ActionMenuItem("Copier vers…", symbol: "folder.badge.plus") { [weak self] in
                guard let folder = Dialogs.chooseFolder("Où copier ces fichiers ?", button: "Copier ici") else { return }
                self?.perform(.copyTo(folder: folder), on: items, shelfID: shelfID)
            },
            ActionMenuItem("Déplacer vers…", symbol: "folder", isEnabled: !owned.isEmpty) { [weak self] in
                guard let folder = Dialogs.chooseFolder("Où déplacer ces fichiers ?", button: "Déplacer ici") else { return }
                self?.perform(.moveTo(folder: folder), on: items, shelfID: shelfID)
            },
            entry(.zip, shelfID, items)
        ]
        let images = urls.filter(FileActionRunner.isImage)
        if !images.isEmpty {
            entries.append(.submenu("Images", symbol: "photo.on.rectangle", items: imageEntries(shelfID, items, count: images.count)))
        }
        entries += [
            ActionMenuItem("Renommer…", symbol: "pencil", isEnabled: !owned.isEmpty) { [weak self] in self?.renameFiles(owned, shelfID: shelfID) },
            ActionMenuItem("Lire les informations", symbol: "info.circle") { [weak self] in self?.showInfo(urls) },
            .submenu("Mes actions", symbol: "star", menu: LazyMenu { [weak self] in self?.customEntries(shelfID, items, urls) ?? [] }),
            ActionMenuItem("Mettre à la corbeille…", symbol: "trash", isEnabled: !owned.isEmpty) { [weak self] in
                self?.trash(items, shelfID: shelfID)
            }
        ]
        return entries
    }

    private func imageEntries(_ shelfID: UUID, _ items: [ShelfItem], count: Int) -> [NSMenuItem] {
        func choice(_ title: String, _ action: FileAction) -> NSMenuItem {
            ActionMenuItem(title) { [weak self] in self?.perform(action, on: items, shelfID: shelfID) }
        }
        var sizes: [NSMenuItem] = Self.sizes.map { choice("\($0) px", .resize(maxSide: $0)) }
        sizes.append(ActionMenuItem("Autre taille…") { [weak self] in
            guard let side = Dialogs.askSize() else { return }
            self?.perform(.resize(maxSide: side), on: items, shelfID: shelfID)
        })
        var entries: [NSMenuItem] = [
            .submenu("Redimensionner", symbol: FileAction.resize(maxSide: 1).symbolName, items: sizes),
            .submenu("Convertir en", symbol: FileAction.convert(.jpeg).symbolName, items: ImageFormat.allCases.map { choice($0.label, .convert($0)) }),
            .submenu("Compresser", symbol: FileAction.compress(.medium).symbolName, items: CompressionLevel.allCases.map { choice($0.label, .compress($0)) })
        ]
        if count > 1 {
            entries.append(.submenu("Assembler", symbol: FileAction.stitch(.vertical).symbolName, items: StitchDirection.allCases.map { choice($0.label, .stitch($0)) }))
        }
        return entries + [FileAction.makePDF, .removeMetadata, .extractText].map { entry($0, shelfID, items) }
    }

    private func customEntries(_ shelfID: UUID, _ items: [ShelfItem], _ urls: [URL]) -> [NSMenuItem] {
        var entries: [NSMenuItem] = preferences.customActions.map { custom in
            ActionMenuItem(custom.name, symbol: custom.action.symbolName) { [weak self] in
                self?.perform(custom.action, on: items, shelfID: shelfID)
            }
        }
        let available = scripts.scripts()
        if !available.isEmpty {
            if !entries.isEmpty { entries.append(.separator()) }
            entries += available.map { script in
                ActionMenuItem(script.deletingPathExtension().lastPathComponent, symbol: "terminal") { [weak self] in
                    self?.run(script, on: urls, shelfID: shelfID)
                }
            }
        }
        if entries.isEmpty { entries.append(.note("Aucune action enregistrée")) }
        entries.append(.separator())
        entries.append(ActionMenuItem("Gérer mes actions…") { [weak self] in self?.onOpenPreferences?() })
        return entries
    }

    private func settingsEntries(_ shelf: Shelf) -> [NSMenuItem] {
        let id = shelf.id
        let store = store
        let preferences = preferences
        var colors: [NSMenuItem] = [
            ActionMenuItem("Aucune", isOn: shelf.color == nil) { store.setColor(nil, for: id) }
        ]
        colors += ShelfColor.allCases.map { color in
            let item = ActionMenuItem(color.label, isOn: shelf.color == color) { store.setColor(color, for: id) }
            item.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(paletteColors: [Tokens.shelfTint(color)]))
            return item
        }
        return [
            sortEntry(shelf),
            .submenu("Personnaliser", symbol: "paintbrush", items: [
                renameEntry(shelf),
                .submenu("Couleur", items: colors),
                ActionMenuItem("Épingler dans la liste", isOn: shelf.isPinned) { store.setPinned(!shelf.isPinned, for: id) },
                ActionMenuItem("Garder sur ce bureau", isOn: shelf.staysOnOneSpace) { store.setStaysOnOneSpace(!shelf.staysOnOneSpace, for: id) }
            ]),
            .submenu("Cette étagère seulement", symbol: "slider.horizontal.3", items: ownRuleEntries(shelf)),
            ActionMenuItem("Déplacer au lieu de copier en sortant", isOn: preferences.movesOnDragOut) { preferences.movesOnDragOut.toggle() }
        ]
    }

    /// Choices that replace the general settings for one shelf.
    private func ownRuleEntries(_ shelf: Shelf) -> [NSMenuItem] {
        let id = shelf.id
        let store = store
        var entries: [NSMenuItem] = [
            .sectionHeader(title: "En sortant"),
            ActionMenuItem("Comme les réglages", isOn: shelf.movesOnDragOut == nil) { store.setMovesOnDragOut(nil, for: id) },
            ActionMenuItem("Toujours copier", isOn: shelf.movesOnDragOut == false) { store.setMovesOnDragOut(false, for: id) },
            ActionMenuItem("Toujours déplacer", isOn: shelf.movesOnDragOut == true) { store.setMovesOnDragOut(true, for: id) },
            .sectionHeader(title: "Fermer après la sortie"),
            ActionMenuItem("Comme les réglages", isOn: shelf.closeAfterDragOut == nil) { store.setCloseAfterDragOut(nil, for: id) }
        ]
        entries += CloseAfterDragOut.allCases.map { rule in
            ActionMenuItem(rule.label, isOn: shelf.closeAfterDragOut == rule) { store.setCloseAfterDragOut(rule, for: id) }
        }
        return entries
    }

    private func closingEntries(_ shelf: Shelf) -> [NSMenuItem] {
        var entries: [NSMenuItem] = []
        let id = shelf.id
        let store = store
        if !shelf.isEmpty { entries.append(ActionMenuItem("Vider l'étagère", symbol: "eraser") { store.clearShelf(id) }) }
        if shelf.presentation == .floating {
            entries.append(ActionMenuItem("Ranger au bord", symbol: "sidebar.right") { [weak self] in self?.onDockRequested?(id) })
        }
        entries.append(ActionMenuItem("Fermer l'étagère", symbol: "xmark", key: "w") { store.closeShelf(id) })
        return entries
    }

    private func entry(_ action: FileAction, _ shelfID: UUID, _ items: [ShelfItem]) -> NSMenuItem {
        ActionMenuItem(action.label, symbol: action.symbolName) { [weak self] in
            self?.perform(action, on: items, shelfID: shelfID)
        }
    }

    // MARK: - Running actions

    func perform(_ action: FileAction, on items: [ShelfItem], shelfID: UUID, replacesContent: Bool = false) {
        preferences.remember(action)
        let files = items.compactMap(\.fileURL)
        switch action {
        case .airDrop: share(items, through: .sendViaAirDrop, named: action.label)
        case .mail: share(items, through: .composeEmail, named: action.label)
        case .messages: share(items, through: .composeMessage, named: action.label)
        case .openWith(let app):
            guard !files.isEmpty else { return report(ActionError.nothingToDo, for: action.label, shelfID: shelfID) }
            NSWorkspace.shared.open(files, withApplicationAt: app, configuration: .init()) { [weak self] _, error in
                guard let detail = error?.localizedDescription else { return }
                Task { @MainActor in self?.showProblem(action.label, detail, shelfID: shelfID) }
            }
        case .moveTo:
            // Text and links have no file of the user's to move
            start(action, on: Self.realFiles(items), shelfID: shelfID)
        default:
            start(action, on: files, shelfID: shelfID, replacesContent: replacesContent)
        }
    }

    private func start(_ action: FileAction, on urls: [URL], shelfID: UUID, replacesContent: Bool = false) {
        let workspace = PasteboardIngester.defaultTempDirectory().appendingPathComponent("Actions", isDirectory: true)
        say(action == .extractText ? "Lecture du texte…" : "En cours…", shelfID: shelfID, lasting: true)
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try FileActionRunner.run(action, on: urls, workspace: workspace) }
            }.value
            switch result {
            case .success(let outcome): self?.finish(action, outcome, shelfID: shelfID, replacesContent: replacesContent)
            case .failure(let error): self?.report(error, for: action.label, shelfID: shelfID)
            }
        }
    }

    private func finish(_ action: FileAction, _ outcome: ActionOutcome, shelfID: UUID, replacesContent: Bool) {
        var message: String?
        if let text = outcome.text {
            if text.isEmpty {
                message = "Aucun texte trouvé"
            } else {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                message = "Texte copié"
            }
        }
        if !outcome.relocated.isEmpty {
            store.relocate(outcome.relocated)
            message = outcome.relocated.count == 1 ? "Fichier déplacé" : "\(outcome.relocated.count) fichiers déplacés"
        }
        if outcome.copiedCount > 0 { message = outcome.copiedCount == 1 ? "Fichier copié" : "\(outcome.copiedCount) fichiers copiés" }
        if !outcome.createdFiles.isEmpty {
            message = "Terminé"
            onResults?(keep(outcome.createdFiles), shelfID, replacesContent)
        }
        say(message, shelfID: shelfID)
        if preferences.closesAfterAction, message != nil, !replacesContent, outcome.failures.isEmpty { store.closeShelf(shelfID) }
        if !outcome.failures.isEmpty {
            showProblem(action.label, outcome.failures.prefix(6).joined(separator: "\n"), shelfID: shelfID, keepsMessage: true)
        }
    }

    /// Results go to the folder the user chose, if any. Otherwise, or if it is unreachable, they stay temporary.
    private func keep(_ files: [URL]) -> [ShelfItem] {
        var moved: [URL: URL] = [:]
        if let folder = preferences.resultsFolder {
            let outcome = FilePlacement.place(files, into: folder, moving: true)
            moved = outcome.relocated
            if !outcome.failures.isEmpty {
                Dialogs.showProblem(
                    "Résultats gardés temporairement",
                    "Le dossier « \(folder.lastPathComponent) » n'est pas accessible. Sors les fichiers de l'étagère avant de quitter Posa."
                )
            }
        }
        return files.map { file in
            moved[file].map { ShelfItem.fromFileURL($0) } ?? ShelfItem.fromFileURL(file, isManagedTemporary: true)
        }
    }

    private func share(_ items: [ShelfItem], through name: NSSharingService.Name, named label: String) {
        let objects = items.map(\.shareableObject)
        guard let service = NSSharingService(named: name), service.canPerform(withItems: objects) else {
            Dialogs.showProblem("\(label) n'est pas disponible", "Ce service refuse ces éléments ou n'est pas activé sur ce Mac.")
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        service.perform(withItems: objects)
    }

    private func run(_ script: URL, on urls: [URL], shelfID: UUID) {
        say("Script en cours…", shelfID: shelfID, lasting: true)
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { Result { try ScriptLibrary.run(script, on: urls) } }.value
            switch result {
            case .success: self?.say("Script terminé", shelfID: shelfID)
            case .failure(let error): self?.report(error, for: script.lastPathComponent, shelfID: shelfID)
            }
        }
    }

    // MARK: - Direct actions

    private func openAll(_ items: [ShelfItem]) {
        if items.count > Self.maxSilentOpen, !Dialogs.confirm(
            "Ouvrir \(items.count) fichiers ?", detail: "Cela peut lancer plusieurs apps et ralentir ton Mac un moment.", button: "Ouvrir"
        ) { return }
        items.forEach(open)
    }

    func open(_ item: ShelfItem) {
        switch item.kind {
        case .webURL(let url, _): NSWorkspace.shared.open(url)
        case .file, .text: if let url = item.fileURL { NSWorkspace.shared.open(url) }
        }
    }

    func copy(_ items: [ShelfItem], shelfID: UUID) {
        guard !items.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(items.map { $0.makeClipboardWriter() })
        say(items.count == 1 ? "Copié" : "\(items.count) éléments copiés", shelfID: shelfID)
    }

    private static func holdsText(_ item: ShelfItem) -> Bool {
        if case .text = item.kind { return true }
        guard let url = item.fileURL else { return false }
        return UTType(filenameExtension: url.pathExtension)?.conforms(to: .text) == true
    }

    private static func readText(_ url: URL) -> String? {
        var encoding = String.Encoding.utf8
        return (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, usedEncoding: &encoding))
    }

    private func copyText(_ items: [ShelfItem], shelfID: UUID) {
        var texts: [String] = []
        var refused: [String] = []
        for item in items where Self.holdsText(item) {
            if case .text(let content, _) = item.kind {
                texts.append(content)
            } else if let url = item.fileURL, item.byteSize <= Self.maxTextBytes,
                      let content = Self.readText(url) {
                texts.append(content)
            } else {
                refused.append(item.displayName)
            }
        }
        if !texts.isEmpty {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(texts.joined(separator: "\n\n"), forType: .string)
            say("Texte copié", shelfID: shelfID)
        }
        if !refused.isEmpty {
            showProblem("Texte non copié", "Illisible ou trop gros : \(refused.joined(separator: ", ")).", shelfID: shelfID, keepsMessage: true)
        }
    }

    private func renameFiles(_ urls: [URL], shelfID: UUID) {
        guard let rename = Dialogs.askRename(urls) else { return }
        do {
            let moves = try rename.apply(to: urls)
            store.relocate(moves)
            say(moves.count == 1 ? "Fichier renommé" : "\(moves.count) fichiers renommés", shelfID: shelfID)
        } catch {
            report(error, for: "Rien n'a été renommé", shelfID: shelfID)
        }
    }

    private func trash(_ items: [ShelfItem], shelfID: UUID) {
        let urls = Self.realFiles(items)
        let title = urls.count == 1
            ? "Mettre « \(urls[0].lastPathComponent) » à la corbeille ?"
            : "Mettre \(urls.count) fichiers à la corbeille ?"
        guard Dialogs.confirm(title, detail: "Les vrais fichiers partent, pas seulement l'étagère. Tu peux les récupérer dans la corbeille.", button: "Mettre à la corbeille") else { return }
        NSWorkspace.shared.recycle(urls) { [weak self] trashed, error in
            let gone = Set(trashed.keys.map(\.standardizedFileURL.path))
            let detail = error?.localizedDescription
            Task { @MainActor in
                guard let self else { return }
                let ids = items.filter { $0.fileURL.map { gone.contains($0.standardizedFileURL.path) } ?? false }.map(\.id)
                self.store.forgetItems(Set(ids), from: shelfID)
                if let detail { self.showProblem("Tout n'est pas parti à la corbeille", detail, shelfID: shelfID) }
            }
        }
    }

    /// Finder's own "Get Info" window, through its public service (no permission needed).
    private func showInfo(_ urls: [URL]) {
        let board = NSPasteboard.withUniqueName()
        board.writeObjects(urls as [NSURL])
        if !NSPerformService("Finder/Show Info", board) { NSSound.beep() }
        board.releaseGlobally()
    }

    private static func realFiles(_ items: [ShelfItem]) -> [URL] {
        items.compactMap {
            guard case .file(let url, _, _) = $0.kind else { return nil }
            return url
        }
    }

    // MARK: - Feedback

    private func say(_ text: String?, shelfID: UUID, lasting: Bool = false) {
        panelProvider?(shelfID)?.showMessage(text, lasting: lasting)
    }

    private func report(_ error: Error, for title: String, shelfID: UUID) {
        showProblem(title, error.localizedDescription, shelfID: shelfID)
    }

    private func showProblem(_ title: String, _ detail: String, shelfID: UUID, keepsMessage: Bool = false) {
        if !keepsMessage { say(nil, shelfID: shelfID) }
        Dialogs.showProblem(title, detail)
    }
}
