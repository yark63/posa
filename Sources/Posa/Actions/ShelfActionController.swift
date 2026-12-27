import AppKit
import UniformTypeIdentifiers

/// Runs what the user picks in a shelf menu, and reports the result on that shelf.
@MainActor
final class ShelfActionController {
    private let store: ShelfStore
    private let preferences: PreferencesStore
    private let scripts = ScriptLibrary()
    private lazy var menuBuilder = ShelfMenuBuilder(store: store, preferences: preferences, scripts: scripts, executor: self)

    var panelProvider: ((UUID) -> FloatingShelfPanel?)?
    /// Files created by an action, to show beside the shelf they come from, or in place of its content.
    /// `replaced` lists the files whose result takes their place; the others stay on the shelf.
    var onResults: ((_ items: [ShelfItem], _ shelfID: UUID, _ replaced: Set<URL>?) -> Void)?
    /// Part of a shelf leaves for a shelf of its own.
    var onSplit: ((_ items: [ShelfItem], _ shelfID: UUID) -> Void)?
    var onDockRequested: ((UUID) -> Void)?
    var onPasteRequested: ((UUID) -> Void)?
    var onExpandRequested: ((UUID) -> Void)?
    var onOpenPreferences: (() -> Void)?

    private var scriptTasks: [(id: UUID, name: String, task: Task<Void, Never>)] = []
    private static let maxSilentOpen = 8
    private static let maxTextBytes = 5_000_000

    init(store: ShelfStore, preferences: PreferencesStore) {
        self.store = store
        self.preferences = preferences
    }

    // MARK: - Menu delegation

    func paletteImages(for shelfID: UUID, items: [ShelfItem]) -> [NSMenuItem] {
        menuBuilder.paletteImages(for: shelfID, items: items)
    }

    func paletteOthers(for shelfID: UUID, items: [ShelfItem], sharePoint: @escaping () -> (NSView, NSRect)?) -> [NSMenuItem] {
        menuBuilder.paletteOthers(for: shelfID, items: items, sharePoint: sharePoint)
    }

    func paletteOptions(for shelfID: UUID) -> [NSMenuItem] {
        menuBuilder.paletteOptions(for: shelfID)
    }

    func menu(for shelfID: UUID, items: [ShelfItem]) -> NSMenu? {
        menuBuilder.menu(for: shelfID, items: items)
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
        let resultsFolder = preferences.resultsFolder
        say(action == .extractText ? "Lecture du texte…" : "En cours…", shelfID: shelfID, lasting: true)
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Result { () -> (outcome: ActionOutcome, keptItems: [ShelfItem], failedFolderName: String?) in
                    let outcome = try FileActionRunner.run(action, on: urls, workspace: workspace)
                    if outcome.createdFiles.isEmpty {
                        return (outcome, [], nil)
                    }
                    let kept = Self.keep(outcome.createdFiles, in: resultsFolder)
                    return (outcome, kept.items, kept.failedFolderName)
                }
            }.value
            switch result {
            case .success(let payload):
                self?.finish(
                    action,
                    payload.outcome,
                    keptItems: payload.keptItems,
                    failedFolderName: payload.failedFolderName,
                    shelfID: shelfID,
                    replacesContent: replacesContent
                )
            case .failure(let error):
                self?.report(error, for: action.label, shelfID: shelfID)
            }
        }
    }

    private func finish(
        _ action: FileAction,
        _ outcome: ActionOutcome,
        keptItems: [ShelfItem],
        failedFolderName: String?,
        shelfID: UUID,
        replacesContent: Bool
    ) {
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
        if !keptItems.isEmpty {
            message = "Terminé"
            if let folderName = failedFolderName {
                Dialogs.showProblem(
                    "Résultats gardés temporairement",
                    "Le dossier « \(folderName) » n'est pas accessible. Sors les fichiers de l'étagère avant de quitter Posa."
                )
            }
            onResults?(keptItems, shelfID, replacesContent ? outcome.processed : nil)
        }
        say(message, shelfID: shelfID)
        if preferences.closesAfterAction, message != nil, !replacesContent, outcome.failures.isEmpty { store.closeShelf(shelfID) }
        if !outcome.failures.isEmpty {
            showProblem(action.label, outcome.failures.prefix(6).joined(separator: "\n"), shelfID: shelfID, keepsMessage: true)
        }
        if !outcome.firstPictureOnly.isEmpty {
            showProblem(
                "Seule la première image a été utilisée",
                "Animation ou document de plusieurs pages : \(outcome.firstPictureOnly.prefix(6).joined(separator: ", ")). L'original n'a pas changé.",
                shelfID: shelfID, keepsMessage: true
            )
        }
    }

    /// Moves created results into the user's chosen folder off the main thread. If unreachable, keeps them temporary.
    private nonisolated static func keep(_ files: [URL], in folder: URL?) -> (items: [ShelfItem], failedFolderName: String?) {
        var moved: [URL: URL] = [:]
        var failedFolderName: String?
        if let folder {
            let outcome = FilePlacement.place(files, into: folder, moving: true)
            moved = outcome.relocated
            if !outcome.failures.isEmpty {
                failedFolderName = folder.lastPathComponent
            }
        }
        let items = files.map { file in
            moved[file].map { ShelfItem.fromFileURL($0) } ?? ShelfItem.fromFileURL(file, isManagedTemporary: true)
        }
        return (items, failedFolderName)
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

    func run(_ script: URL, on urls: [URL], shelfID: UUID) {
        say("Script en cours…", shelfID: shelfID, lasting: true)
        let id = UUID()
        let task = Task { [weak self] in
            var problem: (any Error)?
            do { try await ScriptLibrary.run(script, on: urls) } catch { problem = error }
            self?.scriptTasks.removeAll { $0.id == id }
            switch problem {
            case nil: self?.say("Script terminé", shelfID: shelfID)
            case is CancellationError: self?.say("Script arrêté", shelfID: shelfID)
            case let error?: self?.report(error, for: script.lastPathComponent, shelfID: shelfID)
            }
        }
        scriptTasks.append((id, script.deletingPathExtension().lastPathComponent, task))
    }

    /// Scripts still at work, whatever their shelf: it may have been closed since.
    var runningScripts: [(id: UUID, name: String)] { scriptTasks.map { ($0.id, $0.name) } }

    func stopScript(_ id: UUID) { scriptTasks.first { $0.id == id }?.task.cancel() }

    // MARK: - Direct actions

    func openAll(_ items: [ShelfItem]) {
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

    static func holdsText(_ item: ShelfItem) -> Bool {
        if case .text = item.kind { return true }
        guard let url = item.fileURL else { return false }
        return UTType(filenameExtension: url.pathExtension)?.conforms(to: .text) == true
    }

    private static func readText(_ url: URL) -> String? {
        var encoding = String.Encoding.utf8
        return (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, usedEncoding: &encoding))
    }

    func copyText(_ items: [ShelfItem], shelfID: UUID) {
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

    func renameFiles(_ urls: [URL], shelfID: UUID) {
        guard let rename = Dialogs.askRename(urls) else { return }
        do {
            let moves = try rename.apply(to: urls)
            store.relocate(moves)
            say(moves.count == 1 ? "Fichier renommé" : "\(moves.count) fichiers renommés", shelfID: shelfID)
        } catch {
            report(error, for: "Rien n'a été renommé", shelfID: shelfID)
        }
    }

    func trash(_ items: [ShelfItem], shelfID: UUID) {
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
    func showInfo(_ urls: [URL]) {
        let board = NSPasteboard.withUniqueName()
        board.writeObjects(urls as [NSURL])
        if !NSPerformService("Finder/Show Info", board) { NSSound.beep() }
        board.releaseGlobally()
    }

    static func realFiles(_ items: [ShelfItem]) -> [URL] {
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
