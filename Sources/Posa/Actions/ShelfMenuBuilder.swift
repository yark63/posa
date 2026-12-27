import AppKit

/// Typed identifiers for shelf menu actions so the palette filters entries by identity, never by localized titles.
enum ShelfMenuActionID: Hashable {
    case open
    case quickLook
    case openWith
    case revealInFinder
    case paste
    case copy
    case copyPaths
    case copyText
    case copyTo
    case moveTo
    case zip
    case images
    case rename
    case showInfo
    case customActions
    case trash
}

/// Builds both the full right-click context menu and the structured pages of `ShelfActionPalettePanel`.
@MainActor
final class ShelfMenuBuilder {
    private typealias TaggedItem = (id: ShelfMenuActionID, item: NSMenuItem)

    private static let maxApps = 12
    private static let sizes = [2400, 1600, 1080, 800]
    /// Actions already shown on the first page of the palette (excluded from "Autres actions").
    private static let paletteFirstPageIDs: Set<ShelfMenuActionID> = [
        .quickLook, .copy, .copyTo, .zip, .images, .customActions
    ]

    private let store: ShelfStore
    private let preferences: PreferencesStore
    private let scripts: ScriptLibrary
    private weak var executor: ShelfActionController?
    private var sharePicker: NSSharingServicePicker?

    init(store: ShelfStore, preferences: PreferencesStore, scripts: ScriptLibrary, executor: ShelfActionController) {
        self.store = store
        self.preferences = preferences
        self.scripts = scripts
        self.executor = executor
    }

    // MARK: - Palette pages

    /// The usual conversions first, one click each.
    func paletteImages(for shelfID: UUID, items: [ShelfItem]) -> [NSMenuItem] {
        let count = items.compactMap(\.fileURL).filter(FileActionRunner.isImage).count
        let formats: [NSMenuItem] = [ImageFormat.heic, .tiff].map { entry(.convert($0), shelfID, items) }
        var entries: [NSMenuItem] = [.convert(.jpeg), .convert(.png)].map { entry($0, shelfID, items) }
        entries.append(resizeSubmenu(title: "Réduire la taille", shelfID: shelfID, items: items))
        entries += [FileAction.makePDF, .extractText].map { entry($0, shelfID, items) }
        entries.append(.separator())
        entries.append(compressSubmenu(shelfID: shelfID, items: items))
        if count > 1 {
            entries.append(stitchSubmenu(shelfID: shelfID, items: items))
        }
        entries += [
            .submenu("Autres formats", symbol: FileAction.convert(.heic).symbolName, items: formats),
            entry(.removeMetadata, shelfID, items)
        ]
        return entries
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
        func rest(_ entries: [TaggedItem]) -> [NSMenuItem] {
            entries.filter { !Self.paletteFirstPageIDs.contains($0.id) }.map(\.item)
        }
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

    // MARK: - Full right-click menu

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
            section([ActionMenuItem("Ouvrir en étagère flottante", symbol: "macwindow") { [weak self] in self?.executor?.onExpandRequested?(shelfID) }])
        }
        if !items.isEmpty {
            section(recentEntries(shelfID, items))
            section(openEntries(shelfID, items).map(\.item))
            section(shareEntries(shelfID, items))
        }
        section(copyEntries(shelfID, items).map(\.item))
        section(fileEntries(shelfID, items).map(\.item))
        section(selectionEntries(shelf, items))
        section(settingsEntries(shelf))
        section(closingEntries(shelf))
        return menu
    }

    // MARK: - Section builders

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
            ActionMenuItem("Mettre dans une nouvelle étagère", symbol: "rectangle.stack.badge.plus") { [weak self] in self?.executor?.onSplit?(items, shelf.id) },
            ActionMenuItem("Retirer de l'étagère", symbol: "minus.circle") { items.forEach { store.removeItem($0.id, from: shelf.id) } }
        ]
    }

    private func openEntries(_ shelfID: UUID, _ items: [ShelfItem]) -> [TaggedItem] {
        let urls = items.compactMap(\.fileURL)
        guard !urls.isEmpty else {
            return [(.open, ActionMenuItem("Ouvrir", symbol: "arrow.up.forward.app") { [weak self] in items.forEach { self?.executor?.open($0) } })]
        }
        return [
            (.open, ActionMenuItem("Ouvrir", symbol: "arrow.up.right.square") { [weak self] in self?.executor?.openAll(items) }),
            (.quickLook, ActionMenuItem("Coup d'œil", symbol: "eye", key: " ", modifiers: []) {
                QuickLookCoordinator.shared.togglePreview(items: items)
            }),
            (.openWith, .submenu("Ouvrir avec", symbol: "arrow.up.forward.app", menu: LazyMenu { [weak self] in
                self?.applicationEntries(shelfID, items, urls) ?? []
            })),
            (.revealInFinder, ActionMenuItem("Afficher dans le Finder", symbol: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting(urls)
            })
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
                    self?.executor?.perform(.openWith(app: app), on: items, shelfID: shelfID)
                }
                let icon = NSWorkspace.shared.icon(forFile: app.path)
                icon.size = NSSize(width: 16, height: 16)
                item.image = icon
                return item
            }
        if !entries.isEmpty { entries.append(.separator()) }
        entries.append(ActionMenuItem("Autre app…") { [weak self] in
            guard let app = Dialogs.chooseApplication("Choisis l'app qui ouvrira ces fichiers.") else { return }
            self?.executor?.perform(.openWith(app: app), on: items, shelfID: shelfID)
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

    private func copyEntries(_ shelfID: UUID, _ items: [ShelfItem]) -> [TaggedItem] {
        var entries: [TaggedItem] = [
            (.paste, ActionMenuItem("Ajouter du presse-papiers", symbol: "doc.on.clipboard", key: "v") { [weak self] in self?.executor?.onPasteRequested?(shelfID) })
        ]
        guard !items.isEmpty else { return entries }
        entries.append((.copy, ActionMenuItem(items.count == 1 ? "Copier" : "Copier les \(items.count) éléments", symbol: "doc.on.doc", key: "c") { [weak self] in
            self?.executor?.copy(items, shelfID: shelfID)
        }))
        entries.append((.copyPaths, ActionMenuItem(items.count == 1 ? "Copier le chemin" : "Copier les chemins", symbol: "link") { [weak self] in
            self?.executor?.copyPaths(items, shelfID: shelfID)
        }))
        if items.contains(where: ShelfActionController.holdsText) {
            entries.append((.copyText, ActionMenuItem("Copier le contenu du texte", symbol: "text.quote") { [weak self] in
                self?.executor?.copyText(items, shelfID: shelfID)
            }))
        }
        return entries
    }

    private func fileEntries(_ shelfID: UUID, _ items: [ShelfItem]) -> [TaggedItem] {
        let urls = items.compactMap(\.fileURL)
        guard !urls.isEmpty else { return [] }
        let owned = ShelfActionController.realFiles(items)
        var entries: [TaggedItem] = [
            (.copyTo, ActionMenuItem("Copier vers…", symbol: "folder.badge.plus") { [weak self] in
                self?.executor?.copyToChosenFolder(items, shelfID: shelfID)
            }),
            (.moveTo, ActionMenuItem("Déplacer vers…", symbol: "folder", isEnabled: !owned.isEmpty) { [weak self] in
                guard let folder = Dialogs.chooseFolder("Où déplacer ces fichiers ?", button: "Déplacer ici") else { return }
                self?.executor?.perform(.moveTo(folder: folder), on: items, shelfID: shelfID)
            }),
            (.zip, entry(.zip, shelfID, items))
        ]
        let images = urls.filter(FileActionRunner.isImage)
        if !images.isEmpty {
            entries.append((.images, .submenu("Images", symbol: "photo.on.rectangle", items: imageEntries(shelfID, items, count: images.count))))
        }
        entries += [
            (.rename, ActionMenuItem("Renommer…", symbol: "pencil", isEnabled: !owned.isEmpty) { [weak self] in self?.executor?.renameFiles(owned, shelfID: shelfID) }),
            (.showInfo, ActionMenuItem("Lire les informations", symbol: "info.circle") { [weak self] in self?.executor?.showInfo(urls) }),
            (.customActions, .submenu("Mes actions", symbol: "star", menu: LazyMenu { [weak self] in self?.customEntries(shelfID, items, urls) ?? [] })),
            (.trash, ActionMenuItem("Mettre à la corbeille…", symbol: "trash", isEnabled: !owned.isEmpty) { [weak self] in
                self?.executor?.trash(items, shelfID: shelfID)
            })
        ]
        return entries
    }

    private func imageEntries(_ shelfID: UUID, _ items: [ShelfItem], count: Int) -> [NSMenuItem] {
        var entries: [NSMenuItem] = [
            resizeSubmenu(title: "Redimensionner", shelfID: shelfID, items: items),
            .submenu("Convertir en", symbol: FileAction.convert(.jpeg).symbolName, items: ImageFormat.allCases.map { choice($0.label, .convert($0), shelfID: shelfID, items: items) }),
            compressSubmenu(shelfID: shelfID, items: items)
        ]
        if count > 1 {
            entries.append(stitchSubmenu(shelfID: shelfID, items: items))
        }
        return entries + [FileAction.makePDF, .removeMetadata, .extractText].map { entry($0, shelfID, items) }
    }

    private func resizeSubmenu(title: String, shelfID: UUID, items: [ShelfItem]) -> NSMenuItem {
        var sizes: [NSMenuItem] = Self.sizes.map { choice("\($0) px", .resize(maxSide: $0), shelfID: shelfID, items: items) }
        sizes.append(ActionMenuItem("Autre taille…") { [weak self] in
            guard let side = Dialogs.askSize() else { return }
            self?.executor?.perform(.resize(maxSide: side), on: items, shelfID: shelfID)
        })
        return .submenu(title, symbol: FileAction.resize(maxSide: 1).symbolName, items: sizes)
    }

    private func compressSubmenu(shelfID: UUID, items: [ShelfItem]) -> NSMenuItem {
        .submenu("Compresser", symbol: FileAction.compress(.medium).symbolName, items: CompressionLevel.allCases.map {
            choice($0.label, .compress($0), shelfID: shelfID, items: items)
        })
    }

    private func stitchSubmenu(shelfID: UUID, items: [ShelfItem]) -> NSMenuItem {
        .submenu("Assembler", symbol: FileAction.stitch(.vertical).symbolName, items: StitchDirection.allCases.map {
            choice($0.label, .stitch($0), shelfID: shelfID, items: items)
        })
    }

    private func choice(_ title: String, _ action: FileAction, shelfID: UUID, items: [ShelfItem]) -> NSMenuItem {
        ActionMenuItem(title) { [weak self] in self?.executor?.perform(action, on: items, shelfID: shelfID) }
    }

    private func customEntries(_ shelfID: UUID, _ items: [ShelfItem], _ urls: [URL]) -> [NSMenuItem] {
        var entries: [NSMenuItem] = preferences.customActions.map { custom in
            ActionMenuItem(custom.name, symbol: custom.action.symbolName) { [weak self] in
                self?.executor?.perform(custom.action, on: items, shelfID: shelfID)
            }
        }
        let available = scripts.scripts()
        if !available.isEmpty {
            if !entries.isEmpty { entries.append(.separator()) }
            entries += available.map { script in
                ActionMenuItem(script.deletingPathExtension().lastPathComponent, symbol: "terminal") { [weak self] in
                    self?.executor?.run(script, on: urls, shelfID: shelfID)
                }
            }
        }
        for (id, script) in executor?.runningScripts ?? [] {
            entries.append(ActionMenuItem("Arrêter « \(script) »", symbol: "stop.circle") { [weak self] in
                self?.executor?.stopScript(id)
            })
        }
        if entries.isEmpty { entries.append(.note("Aucune action enregistrée")) }
        entries.append(.separator())
        entries.append(ActionMenuItem("Gérer mes actions…") { [weak self] in self?.executor?.onOpenPreferences?() })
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
            entries.append(ActionMenuItem("Ranger au bord", symbol: "sidebar.right") { [weak self] in self?.executor?.onDockRequested?(id) })
        }
        entries.append(ActionMenuItem("Fermer l'étagère", symbol: "xmark", key: "w") { store.closeShelf(id) })
        return entries
    }

    private func entry(_ action: FileAction, _ shelfID: UUID, _ items: [ShelfItem]) -> NSMenuItem {
        ActionMenuItem(action.label, symbol: action.symbolName) { [weak self] in
            self?.executor?.perform(action, on: items, shelfID: shelfID)
        }
    }
}
