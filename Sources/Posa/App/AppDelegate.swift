import AppKit
import Foundation
import WidgetKit

/// Central coordinator for Posa: connects `ShelfStore`, `StatusBarController`,
/// `FloatingShelfPanel`s, `EdgeDockPanel`s, `NotchShelfPanel`s, and zero-permission triggers.
@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    /// The running app, for the Shortcuts actions.
    public private(set) static weak var shared: AppDelegate?

    private let store = ShelfStore()
    private let preferences = PreferencesStore()
    private let hotKeyManager = GlobalHotKeyManager()
    private let shakeMonitor = MouseShakeMonitor()

    private var statusBarController: StatusBarController?
    private let recentArchive = RecentShelvesArchive()
    private var floatingPanels: [UUID: FloatingShelfPanel] = [:]
    private var edgePanels: [UUID: EdgeDockPanel] = [:]
    private var notchPanels: [NotchShelfPanel] = []
    private var preferencesController: PreferencesWindowController?
    private var guideController: QuickGuideWindowController?
    private var activePalette: ShelfActionPalettePanel?
    private var widgetRefresh: Task<Void, Never>?
    private lazy var actions = ShelfActionController(store: store, preferences: preferences)
    private var folderWatchers: [WatchedFolder: FolderWatcher] = [:]
    private var watchedShelves: [URL: UUID] = [:]
    /// Where the next shelf created by the store must appear.
    private var nextAnchor: NSPoint?
    /// True when the next shelf is summoned by mouse-shake so it appears immediately at full opacity for CoreDrag.
    private var nextAppearInstant = false

    private var updateController: UpdateController?

    public func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        NSApp.setActivationPolicy(.accessory)

        updateController = UpdateController()
        let isFirstLaunch = preferences.takeFirstLaunch()
        purgeLeftoverTemporaryFiles()
        setupStore()
        setupActions()
        setupStatusBar()
        setupHotKeys()
        setupNotchPanels()
        applyPreferences()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScreenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        NSApp.servicesProvider = self
        if isFirstLaunch { openGuide() }
    }

    /// Files opened with Posa from Shortcuts, Raycast, Alfred or `open -a Posa`, and `posa://` commands.
    /// Any web page can call a `posa://` link: these commands never let the link choose a file.
    public func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        add(files.map { ShelfItem.fromFileURL($0) }, near: preferredAnchor())
        for url in urls where url.scheme == "posa" {
            switch url.host() {
            case "new": perform(.newShelf)
            case "clipboard": perform(.clipboard)
            case "reopen": perform(.reopen)
            case "recent":
                // From the widget. An unknown identifier is ignored in silence.
                if let id = UUID(uuidString: url.lastPathComponent), store.recentShelves.contains(where: { $0.id == id }) { reopenRecentShelf(id) }
            case "shared":
                let board = NSPasteboard(name: Self.sharePasteboard)
                add(PasteboardIngester.extractItems(from: board), near: preferredAnchor())
                board.clearContents()
            default: break
            }
        }
    }

    /// Filled by the share extension, emptied as soon as it is read.
    private static let sharePasteboard = NSPasteboard.Name("dev.yark63.posa.share")

    public enum Command: Sendable { case newShelf, clipboard, reopen }

    public func perform(_ command: Command) {
        switch command {
        case .newShelf: openNewFloatingShelf(near: preferredAnchor())
        case .clipboard: ingestClipboardToShelf()
        case .reopen: performUndo()
        }
    }

    public enum IncomingFile: Sendable {
        case reference(URL)
        case data(Data, name: String)
    }

    public func receive(_ files: [IncomingFile]) {
        add(files.compactMap { file in
            switch file {
            case .reference(let url): return .fromFileURL(url)
            case .data(let data, let name): return PasteboardIngester.storeTemporary(data, named: name)
            }
        }, near: preferredAnchor())
    }

    public var currentShelfFiles: [URL] {
        store.shelves.last { !$0.isEmpty }?.items.compactMap(\.fileURL) ?? []
    }

    /// Finder service "Ajouter à Posa" (right-click > Services).
    @objc func addToPosa(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let items = PasteboardIngester.extractItems(from: pasteboard)
        guard !items.isEmpty else {
            error.pointee = "Posa n'a trouvé aucun fichier."
            return
        }
        add(items, near: NSEvent.mouseLocation)
    }

    /// After a crash, Posa's own results and clipboard files could stay behind. Only its private folder is emptied,
    /// and never while another copy of Posa is using it.
    private func purgeLeftoverTemporaryFiles() {
        guard let identifier = Bundle.main.bundleIdentifier,
              NSRunningApplication.runningApplications(withBundleIdentifier: identifier).allSatisfy({ $0 == .current }) else { return }
        try? FileManager.default.removeItem(at: PasteboardIngester.defaultTempDirectory())
    }

    /// Also asked before an update restarts Posa.
    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let lost = store.unsavedTemporaryItems
        guard !lost.isEmpty else { return .terminateNow }
        let names = lost.prefix(3).map { "« \($0.displayName) »" }.joined(separator: ", ")
        let others = lost.count > 3 ? " et \(lost.count - 3) de plus" : ""
        let quits = Dialogs.confirm(
            lost.count == 1 ? "Quitter et perdre un élément ?" : "Quitter et perdre \(lost.count) éléments ?",
            detail: "Seulement sur tes étagères : \(names)\(others). Pour garder un élément, annule puis glisse-le dans un dossier.",
            button: "Quitter"
        )
        return quits ? .terminateNow : .terminateCancel
    }

    public func applicationWillTerminate(_ notification: Notification) {
        hotKeyManager.unregisterAll()
        shakeMonitor.stop()
        folderWatchers.values.forEach { $0.stop() }
        QuickLookCoordinator.shared.closeIfVisible()
        ThumbnailLoader.shared.purgeCache()
        // Never touches original user files; removes only Posa-managed temp files (clipboard screenshots/text)
        store.cleanupAllManagedTemporaryFiles()
    }

    // MARK: - Wiring

    private func setupStore() {
        store.restoreRecentShelves(recentArchive.load())
        store.onChange = { [weak self] in
            guard let self else { return }
            self.syncAllPanels()
            if self.recentArchive.save(self.store.shelvesToArchive) { self.refreshWidgets() }
        }
    }

    private func setupActions() {
        actions.panelProvider = { [weak self] in self?.floatingPanels[$0] }
        actions.onOpenPreferences = { [weak self] in self?.openPreferences(tab: .actions) }
        actions.onPasteRequested = { [weak self] in self?.pasteClipboard(into: $0) }
        actions.onDockRequested = { [weak self] id in
            guard let self, let panel = self.floatingPanels[id] else { return }
            self.store.setDockEdge(panel.nearestDockEdge(), for: id)
        }
        actions.onExpandRequested = { [weak self] id in
            let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
            self?.convertNotchToFloating(
                shelfID: id, anchor: NSPoint(x: NSEvent.mouseLocation.x, y: (screen?.visibleFrame.maxY ?? NSEvent.mouseLocation.y) - 12)
            )
        }
        actions.onResults = { [weak self] items, shelfID, replacesContent in
            guard let self else { return }
            // Dropped on an instant action: the shelf was only waiting for the result
            if replacesContent, let shelf = self.store.shelf(id: shelfID) {
                self.store.forgetItems(Set(shelf.items.map(\.id)), from: shelfID)
                self.store.addItems(items, to: shelfID)
                return
            }
            self.openShelf(with: items, near: self.anchor(beside: shelfID))
        }
        actions.onSplit = { [weak self] items, shelfID in
            guard let self else { return }
            let anchor = self.anchor(beside: shelfID)
            self.store.forgetItems(Set(items.map(\.id)), from: shelfID)
            self.openShelf(with: items, near: anchor)
        }
    }

    private func anchor(beside shelfID: UUID) -> NSPoint {
        var anchor = NSEvent.mouseLocation
        if let card = self.floatingPanels[shelfID]?.cardFrame, let visible = self.floatingPanels[shelfID]?.cardScreen?.visibleFrame {
            let step = card.width / 2 + Tokens.Layout.floatingSquareSize / 2 + 16
            let fitsRight = card.midX + step + Tokens.Layout.floatingSquareSize / 2 <= visible.maxX
            anchor = NSPoint(x: card.midX + (fitsRight ? step : -step), y: card.maxY - Tokens.Layout.floatingSquareSize / 2)
        }
        return anchor
    }

    private func setupStatusBar() {
        let controller = StatusBarController()
        controller.canUndoProvider = { [weak self] in
            self?.store.canUndo ?? false
        }
        controller.shortcutProvider = { [weak self] action in
            self?.preferences.shortcut(for: action)
        }
        controller.onNewFloatingShelf = { [weak self] in
            self?.openNewFloatingShelf(near: self?.preferredAnchor() ?? NSEvent.mouseLocation)
        }
        controller.onForgetRecentShelf = { [weak self] in self?.store.forgetRecentShelf($0) }
        controller.onClipboardToShelf = { [weak self] in
            self?.ingestClipboardToShelf()
        }
        controller.onReopenLastShelf = { [weak self] in
            self?.performUndo()
        }
        controller.recentShelvesProvider = { [weak self] in
            self?.store.recentShelves ?? []
        }
        controller.activeShelfCountProvider = { [weak self] in
            self?.store.shelves.count ?? 0
        }
        controller.onReopenRecentShelf = { [weak self] id in
            self?.reopenRecentShelf(id)
        }
        controller.onClearRecentShelves = { [weak self] in
            self?.store.clearRecentShelves()
            self?.recentArchive.forgetDamagedCopy()
        }
        controller.onClearPinnedShelves = { [weak self] in
            self?.store.clearPinnedShelves()
            self?.recentArchive.forgetDamagedCopy()
        }
        controller.onOpenGuide = { [weak self] in self?.openGuide() }
        controller.onOpenPreferences = { [weak self] in
            self?.openPreferences()
        }
        controller.pendingUpdateProvider = { [weak self] in self?.updateController?.pendingVersion }
        controller.onInstallUpdate = { [weak self] in self?.updateController?.check() }
        controller.onQuit = {
            NSApp.terminate(nil)
        }
        controller.onDropItems = { [weak self] items, anchor in
            self?.add(items, near: anchor)
        }
        self.statusBarController = controller
        updateController?.onChange = { [weak self] in
            self?.statusBarController?.refresh()
            self?.preferencesController?.refreshUpdates()
        }
    }

    private func setupHotKeys() {
        hotKeyManager.onAction = { [weak self] action in
            guard let self else { return }
            switch action {
            case .newFloatingShelf:
                self.openNewFloatingShelf(near: self.preferredAnchor())
            case .clipboardToShelf:
                self.ingestClipboardToShelf()
            case .reopenLastShelf:
                self.performUndo()
            case .focusShelf:
                self.focusNextShelf()
            case .closeAllShelves:
                self.store.shelves.map(\.id).forEach(self.store.closeShelf)
            case .toggleDocking:
                self.toggleDocking()
            }
        }
    }

    private func applyPreferences() {
        preferences.onChange = { [weak self] in
            self?.applyPreferences()
        }

        shakeMonitor.onShakeDetected = { [weak self] location in
            self?.summonFloatingShelf(near: location)
        }
        hotKeyManager.register(preferences.shortcuts)
        shakeMonitor.configure(
            shakeEnabled: preferences.shakeTriggerEnabled,
            sensitivity: preferences.shakeSensitivity,
            modifier: preferences.dragModifier,
            ignoredApps: preferences.ignoredApps
        )

        if preferences.notchTriggerEnabled {
            if notchPanels.isEmpty {
                setupNotchPanels()
            }
        } else {
            teardownNotchPanels()
            // Its shelf would stay open with nothing to show it
            if let shelf = store.notchShelf() { convertNotchToFloating(shelfID: shelf.id, anchor: preferredAnchor()) }
        }

        statusBarController?.setIcon(preferences.menuBarIcon)
        for shelf in store.shelves { floatingPanels[shelf.id]?.options = panelOptions(for: shelf) }
        syncNotchPanels()
        syncFolderWatchers()
    }

    private func movesOnDragOut(_ shelf: Shelf?) -> Bool { shelf?.movesOnDragOut ?? preferences.movesOnDragOut }

    private func panelOptions(for shelf: Shelf) -> FloatingShelfPanel.Options {
        var options = FloatingShelfPanel.Options()
        options.movesOnDragOut = movesOnDragOut(shelf)
        options.docksOnDoubleClick = !preferences.ignoresEdgeDoubleClick
        options.snapsToEdges = preferences.snapsToEdges
        options.collapsesOnClickOutside = preferences.collapsesOnClickOutside
        options.showsList = preferences.showsList
        options.instantActions = preferences.instantActions
        return options
    }

    // MARK: - Watched Folders

    private func syncFolderWatchers() {
        let wanted = Set(preferences.watchedFolders)
        for (folder, watcher) in folderWatchers where !wanted.contains(folder) {
            watcher.stop()
            folderWatchers[folder] = nil
        }
        for folder in wanted where folderWatchers[folder] == nil {
            folderWatchers[folder] = FolderWatcher(folder: folder.url, includesSubfolders: folder.includesSubfolders) { [weak self] urls in
                self?.receive(urls, from: folder)
            }
        }
    }

    /// New files join the shelf of their folder, or open it. The focus stays in the current app.
    private func receive(_ urls: [URL], from folder: WatchedFolder) {
        let items = urls.map { ShelfItem.fromFileURL($0) }
            .filter { folder.accepts(name: $0.fileURL?.lastPathComponent ?? $0.displayName, bytes: $0.byteSize) }
        guard !items.isEmpty else { return }
        if !folder.separateShelves, let id = watchedShelves[folder.url], store.shelf(id: id) != nil {
            store.addItems(items, to: id)
            return
        }
        let position: NewShelfPosition = preferences.newShelfPosition == .cursor ? .topRight : preferences.newShelfPosition
        if folder.separateShelves {
            items.forEach { openShelf(with: [$0], near: anchor(for: position), mayFocus: false) }
            return
        }
        let shelf = openShelf(with: items, near: anchor(for: position), name: folder.url.lastPathComponent, mayFocus: false)
        watchedShelves[folder.url] = shelf.id
    }

    // MARK: - Notch Panels (MacBook Notch + External Displays)

    private func setupNotchPanels() {
        teardownNotchPanels()
        guard preferences.notchTriggerEnabled else { return }

        for screen in NSScreen.screens {
            let panel = NotchShelfPanel(screen: screen)
            panel.onDropItems = { [weak self] items, _ in
                self?.handleNotchDrop(items)
            }
            panel.onExpandToFloating = { [weak self] shelfID, anchor in
                self?.convertNotchToFloating(shelfID: shelfID, anchor: anchor)
            }
            panel.menuProvider = { [weak self] shelf in self?.actions.menu(for: shelf.id, items: shelf.items) }
            panel.onDragOutEnded = { [weak self] shelf, operation in
                self?.handleDragOut(of: shelf.items, from: shelf.id, operation: operation)
            }
            panel.orderFrontRegardless()
            notchPanels.append(panel)
        }
        syncNotchPanels()
    }

    private func teardownNotchPanels() {
        for panel in notchPanels {
            panel.orderOut(nil)
        }
        notchPanels.removeAll(keepingCapacity: false)
    }

    @objc private func handleScreenParametersChanged() {
        setupNotchPanels()
    }

    private func handleNotchDrop(_ items: [ShelfItem]) {
        if let existing = store.notchShelf() {
            store.addItems(items, to: existing.id)
        } else {
            store.createShelf(items: items, presentation: .notch)
        }
    }

    private func convertNotchToFloating(shelfID: UUID, anchor: NSPoint) {
        nextAnchor = anchor
        store.setPresentation(.floating, for: shelfID)
        nextAnchor = nil
        if let shelf = store.shelf(id: shelfID) {
            ensureFloatingPanel(for: shelf, anchor: anchor)
        }
    }

    // MARK: - Shelf Actions

    /// Mouse-shake: bring the most recent open shelf beside the cursor instantly so CoreDrag accepts drops on frame 0.
    /// Shelves parked on a screen edge stay there. A new shelf is created only when none is open.
    private func summonFloatingShelf(near mouse: NSPoint) {
        let visible = (NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main)?.visibleFrame
        func beside(_ width: CGFloat) -> NSPoint {
            visible.map { ShelfPlacement.anchor(besides: mouse, cardWidth: width, in: $0) } ?? mouse
        }
        if let open = store.shelves.last(where: { $0.presentation == .floating && $0.dockEdge == nil }),
           let panel = floatingPanels[open.id] {
            panel.recenter(near: beside(panel.cardFrame.width), animated: false)
            offerInstantActions(on: open.id)
            return
        }
        nextAppearInstant = true
        openNewFloatingShelf(near: beside(Tokens.Layout.floatingWidth))
        nextAppearInstant = false
        if let new = store.shelves.last(where: { $0.presentation == .floating && $0.isEmpty }) { offerInstantActions(on: new.id) }
    }

    private func offerInstantActions(on id: UUID) {
        guard NSEvent.pressedMouseButtons & 1 == 1 else { return }
        floatingPanels[id]?.offerInstantActions()
    }

    /// Where a shelf opened from the keyboard or the menu goes, on the screen under the pointer.
    private func preferredAnchor() -> NSPoint { anchor(for: preferences.newShelfPosition) }

    private func anchor(for position: NewShelfPosition) -> NSPoint {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let area = screen?.visibleFrame.insetBy(dx: 1, dy: 1) else { return mouse }
        switch position {
        case .cursor: return mouse
        case .topLeft: return NSPoint(x: area.minX, y: area.maxY)
        case .topRight: return NSPoint(x: area.maxX, y: area.maxY)
        case .bottomLeft: return NSPoint(x: area.minX, y: area.minY)
        case .bottomRight: return NSPoint(x: area.maxX, y: area.minY)
        case .center: return NSPoint(x: area.midX, y: area.midY)
        }
    }

    @discardableResult
    private func openShelf(with items: [ShelfItem], near anchor: NSPoint, name: String? = nil, mayFocus: Bool = true) -> Shelf {
        nextAnchor = anchor
        let shelf = store.createShelf(items: items, presentation: .floating, name: name, sortOrder: preferences.defaultSort)
        nextAnchor = nil
        if preferences.colorsNewShelves {
            let used = store.shelves.compactMap(\.color)
            store.setColor(ShelfColor.allCases.min { a, b in used.count { $0 == a } < used.count { $0 == b } }, for: shelf.id)
        }
        if mayFocus, preferences.focusesNewShelf { floatingPanels[shelf.id]?.makeKey() }
        return shelf
    }

    private var openTarget: Shelf? {
        let candidates = store.shelves.filter { $0.presentation == .floating && $0.dockEdge == nil }
        return candidates.last { $0.isEmpty } ?? (preferences.addTarget == .openShelf ? candidates.last : nil)
    }

    /// Content that arrives from outside a shelf: menu bar icon, clipboard, Finder service.
    private func add(_ items: [ShelfItem], near anchor: NSPoint) {
        guard !items.isEmpty else { return }
        if let target = openTarget {
            store.addItems(items, to: target.id)
            floatingPanels[target.id]?.orderFrontRegardless()
        } else {
            openShelf(with: items, near: anchor)
        }
    }

    private func pasteClipboard(into shelfID: UUID) {
        let items = PasteboardIngester.extractItems(from: .general)
        if items.isEmpty { NSSound.beep() } else { store.addItems(items, to: shelfID) }
    }

    private func focusNextShelf() {
        let open = store.shelves.compactMap { floatingPanels[$0.id] }
        guard !open.isEmpty else {
            NSSound.beep()
            return
        }
        let next = open.firstIndex { $0.isKeyWindow }.map { ($0 + 1) % open.count } ?? open.count - 1
        open[next].orderFrontRegardless()
        open[next].makeKey()
    }

    private func toggleDocking() {
        let floating = store.shelves.filter { $0.presentation == .floating }
        let out = floating.filter { $0.dockEdge == nil }
        if out.isEmpty {
            floating.forEach { store.setDockEdge(nil, for: $0.id) }
        } else {
            for shelf in out { store.setDockEdge(floatingPanels[shelf.id]?.nearestDockEdge() ?? .right, for: shelf.id) }
        }
    }

    private func runInstantAction(_ action: FileAction, on items: [ShelfItem], shelfID: UUID) {
        // The files land in the shelf first, so nothing is lost if the action fails
        store.addItems(items, to: shelfID)
        actions.perform(action, on: items, shelfID: shelfID, replacesContent: true)
    }

    private func dropped(_ items: [ShelfItem], on shelfID: UUID) {
        let wasEmpty = store.shelf(id: shelfID)?.isEmpty ?? false
        store.addItems(items, to: shelfID)
        guard wasEmpty, preferences.docksAfterDrop else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard let self, let panel = self.floatingPanels[shelfID] else { return }
            self.store.setDockEdge(panel.nearestDockEdge(), for: shelfID)
        }
    }

    /// Files that really left are dropped from the shelf. Finder may still be moving them when the drag ends.
    private func handleDragOut(of items: [ShelfItem], from shelfID: UUID, operation: NSDragOperation) {
        let shelf = store.shelf(id: shelfID)
        let closing = shelf?.closeAfterDragOut ?? preferences.closeAfterDragOut
        let everything = store.markTakenOut(Set(items.map(\.id)), from: shelfID)
        guard movesOnDragOut(shelf), !operation.isDisjoint(with: [.move, .generic]) else {
            if everything, closing == .always { store.closeShelf(shelfID) }
            return
        }
        Task { [weak self] in
            var waiting = items.filter { $0.fileURL != nil }
            for delay in [200, 800, 2_000, 6_000] where !waiting.isEmpty {
                try? await Task.sleep(for: .milliseconds(delay))
                guard let self else { return }
                let gone = waiting.filter { !FileManager.default.fileExists(atPath: $0.fileURL?.path ?? "") }
                waiting.removeAll { item in gone.contains { $0.id == item.id } }
                self.store.forgetItems(Set(gone.map(\.id)), from: shelfID)
            }
            guard let self, let shelf = self.store.shelf(id: shelfID) else { return }
            if (closing != .never && shelf.isEmpty) || (closing == .always && everything) { self.store.closeShelf(shelfID) }
        }
    }

    private func openItem(at index: Int, of shelfID: UUID) {
        guard let items = store.shelf(id: shelfID)?.items, items.indices.contains(index) else { return }
        let item = items[index]
        switch preferences.doubleClickAction {
        case .open: actions.open(item)
        case .reveal where item.fileURL != nil: NSWorkspace.shared.activateFileViewerSelecting([item.fileURL!])
        case .quickLook where item.fileURL != nil:
            QuickLookCoordinator.shared.togglePreview(items: items, selectedIndex: index)
        default: actions.open(item)
        }
    }

    private func openNewFloatingShelf(near anchor: NSPoint) {
        // Reuse an already-open empty floating shelf near the user instead of spawning clutter
        if let empty = store.shelves.first(where: { $0.presentation == .floating && $0.isEmpty }) {
            store.setDockEdge(nil, for: empty.id)
            if let panel = floatingPanels[empty.id] {
                panel.recenter(near: anchor, animated: !nextAppearInstant)
            } else {
                ensureFloatingPanel(for: empty, anchor: anchor)
            }
            return
        }

        openShelf(with: [], near: anchor)
    }

    private func ingestClipboardToShelf() {
        // Strictly on-demand read of NSPasteboard.general (zero background clipboard monitoring)
        let items = PasteboardIngester.extractItems(from: .general)
        guard !items.isEmpty else {
            NSSound.beep()
            return
        }
        add(items, near: preferredAnchor())
    }

    private func performUndo() {
        guard let result = store.undo() else { return }
        switch result {
        case .reopenedShelf(let shelf):
            ensureFloatingPanel(for: shelf, anchor: NSEvent.mouseLocation)
        case .restoredItem(_, let shelfID):
            floatingPanels[shelfID]?.orderFrontRegardless()
        }
    }

    private func reopenRecentShelf(_ id: UUID) {
        let reopened = store.reopenRecentShelf(id) { item in
            guard let url = item.fileURL else { return true }
            return FileManager.default.fileExists(atPath: url.path)
        }
        if let reopened {
            floatingPanels[reopened.id]?.recenter(near: NSEvent.mouseLocation, animated: false)
            return
        }
        let alert = NSAlert()
        alert.messageText = "Impossible de rouvrir cette étagère"
        alert.informativeText = "Ses fichiers ont été déplacés ou supprimés, ou leur disque n'est pas branché."
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    private func openGuide() {
        let guide = guideController ?? QuickGuideWindowController(
            content: .init(
                newShelfShortcut: preferences.shortcut(for: .newFloatingShelf)?.displayString,
                opensOnShake: preferences.shakeTriggerEnabled
            ),
            onShakeChange: { [weak self] on in
                self?.preferences.shakeTriggerEnabled = on
                self?.preferencesController?.refreshState()
            },
            onTry: { [weak self] in self?.perform(.newShelf) },
            onSettings: { [weak self] in self?.openPreferences(tab: .triggers) },
            onClose: { [weak self] in self?.guideController = nil }
        )
        guideController = guide
        guide.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Several changes in a row ask for one refresh only.
    private func refreshWidgets() {
        widgetRefresh?.cancel()
        widgetRefresh = Task {
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { WidgetCenter.shared.reloadTimelines(ofKind: "dev.yark63.posa.recent") }
        }
    }

    private func openPreferences(tab: PreferencesWindowController.Tab? = nil) {
        if let existing = preferencesController {
            existing.select(tab)
            existing.refreshState()
            existing.showWindow(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let updates = updateController.map { updater in
            UpdateSettings(
                version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
                pendingVersion: { updater.pendingVersion }, lastCheck: { updater.lastCheck },
                checksDaily: { updater.checksDaily }, setChecksDaily: { updater.checksDaily = $0 }, check: { updater.check() }
            )
        }
        let controller = PreferencesWindowController(
            preferences: preferences,
            updates: updates,
            onRecordingShortcut: { [weak self] recording in
                guard let self else { return }
                // Paused while recording, so the current shortcuts can be typed again
                self.hotKeyManager.register(recording ? [:] : self.preferences.shortcuts)
            },
            onClose: { [weak self] in
                // Release window immediately on close to keep idle RAM minimal
                self?.preferencesController = nil
            }
        )
        controller.select(tab)
        preferencesController = controller
        controller.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - Panel Synchronization & Memory Hygiene

    private func syncAllPanels() {
        let activeIDs = Set(store.shelves.map(\.id))

        // Remove panels whose shelves were closed (animated fast exit)
        for (id, panel) in floatingPanels where !activeIDs.contains(id) {
            floatingPanels.removeValue(forKey: id)
            panel.dismissAnimated {}
        }
        for (id, panel) in edgePanels where !activeIDs.contains(id) {
            panel.orderOut(nil)
            edgePanels.removeValue(forKey: id)
        }

        // Sync active floating / docked shelves
        for shelf in store.shelves where shelf.presentation == .floating {
            if let edge = shelf.dockEdge {
                // Docked on screen edge: glide floating square into the edge and present quiet 10×54 tab
                let referenceMidY = floatingPanels[shelf.id]?.cardFrame.midY ?? (NSScreen.main?.visibleFrame.midY ?? 400)
                let referenceScreen = floatingPanels[shelf.id]?.cardScreen ?? NSScreen.main ?? NSScreen.screens.first

                if let floating = floatingPanels.removeValue(forKey: shelf.id) {
                    floating.dismissAnimated(towardEdge: edge) {}
                }

                if edgePanels[shelf.id] == nil, let screen = referenceScreen {
                    let tab = EdgeDockPanel(
                        shelfID: shelf.id, edge: edge, screen: screen, midY: freeTabMidY(near: referenceMidY, edge: edge, screen: screen)
                    )
                    tab.onUndock = { [weak self] in
                        self?.store.setDockEdge(nil, for: shelf.id)
                    }
                    tab.onDropItems = { [weak self] items in
                        self?.store.addItems(items, to: shelf.id)
                        self?.store.setDockEdge(nil, for: shelf.id)
                    }
                    edgePanels[shelf.id] = tab
                    tab.presentAnimated()
                }
            } else {
                // Undocked floating square: tear down edge tab if present and glide back out from that edge
                var restoreAnchor: NSPoint?
                var restoreEdge: DockEdge?
                if let tab = edgePanels.removeValue(forKey: shelf.id) {
                    let edgeOffset: CGFloat = (tab.edge == .right) ? -(Tokens.Layout.floatingWidth / 2 + 16) : (Tokens.Layout.floatingWidth / 2 + 16)
                    restoreAnchor = NSPoint(x: tab.frame.midX + edgeOffset, y: tab.frame.midY)
                    restoreEdge = tab.edge
                    tab.orderOut(nil)
                }

                if let existing = floatingPanels[shelf.id] {
                    existing.options = panelOptions(for: shelf)
                    existing.update(with: shelf)
                } else {
                    ensureFloatingPanel(for: shelf, anchor: restoreAnchor ?? nextAnchor, fromEdge: restoreEdge)
                }
            }
        }

        syncNotchPanels()

        // Purge Quick Look & thumbnail caches when no shelf is open -> returns idle RAM to ~10-20 MB
        if store.shelves.isEmpty {
            QuickLookCoordinator.shared.closeIfVisible()
            ThumbnailLoader.shared.purgeCache()
        }
    }

    /// Two shelves docked at the same height get their tabs one above the other.
    private func freeTabMidY(near midY: CGFloat, edge: DockEdge, screen: NSScreen) -> CGFloat {
        let step = Tokens.Layout.edgeTabHeight + 8
        let taken = edgePanels.values.filter { $0.edge == edge && screen.frame.intersects($0.frame) }.map(\.frame.midY)
        for index in 0..<24 {
            let offset = CGFloat((index + 1) / 2) * step * (index.isMultiple(of: 2) ? 1 : -1)
            let candidate = midY + offset
            guard screen.visibleFrame.insetBy(dx: 0, dy: step).minY...screen.visibleFrame.maxY - step ~= candidate || index == 0 else { continue }
            if !taken.contains(where: { abs($0 - candidate) < step }) { return candidate }
        }
        return midY
    }

    private func syncNotchPanels() {
        let notchShelf = store.notchShelf()
        for panel in notchPanels {
            panel.movesOnDragOut = movesOnDragOut(notchShelf)
            panel.update(with: notchShelf)
        }
    }

    private func ensureFloatingPanel(for shelf: Shelf, anchor: NSPoint?, fromEdge: DockEdge? = nil) {
        if let existing = floatingPanels[shelf.id] {
            existing.update(with: shelf)
            existing.orderFrontRegardless()
            return
        }

        let panel = FloatingShelfPanel(shelf: shelf, anchorPoint: anchor)
        panel.onDropItems = { [weak self] items in
            self?.dropped(items, on: shelf.id)
        }
        panel.onRemoveItem = { [weak self] itemID in
            self?.store.removeItem(itemID, from: shelf.id)
        }
        panel.onCloseRequested = { [weak self] in
            self?.store.closeShelf(shelf.id)
        }
        panel.onDockRequested = { [weak self] edge in
            self?.store.setDockEdge(edge, for: shelf.id)
        }
        panel.onUndoRequested = { [weak self] in
            self?.performUndo()
        }
        panel.onDockAtEdge = { [weak self] in self?.store.setDockEdge($0, for: shelf.id) }
        panel.onClearRequested = { [weak self] in self?.store.clearShelf(shelf.id) }
        panel.onPasteRequested = { [weak self] in self?.pasteClipboard(into: shelf.id) }
        panel.onCopyRequested = { [weak self] in self?.actions.copy($0, shelfID: shelf.id) }
        panel.onOpenItem = { [weak self] in self?.openItem(at: $0, of: shelf.id) }
        panel.onToggleListRequested = { [weak self] in self?.preferences.showsList.toggle() }
        panel.onInstantAction = { [weak self] in self?.runInstantAction($0, on: $1, shelfID: shelf.id) }
        panel.onDragOutEnded = { [weak self] in self?.handleDragOut(of: $0, from: shelf.id, operation: $1) }
        panel.menuProvider = { [weak self] in self?.actions.menu(for: shelf.id, items: $0) }
        panel.onOpenPalette = { [weak self] items, cardRect in
            self?.togglePalette(for: shelf.id, items: items, anchorCardRect: cardRect)
        }
        panel.options = panelOptions(for: shelf)

        floatingPanels[shelf.id] = panel
        if nextAppearInstant {
            panel.presentImmediatelyForDrop()
        } else {
            panel.presentAnimated(fromEdge: fromEdge)
        }
    }

    private func togglePalette(for shelfID: UUID, items: [ShelfItem], anchorCardRect: NSRect) {
        if let existing = activePalette {
            existing.dismiss()
            activePalette = nil
            return
        }
        guard let shelf = store.shelf(id: shelfID) else { return }
        let callbacks = ShelfActionPalettePanel.Callbacks(
            onPerformAction: { [weak self] action in
                self?.actions.perform(action, on: items, shelfID: shelfID)
            },
            onQuickLook: {
                QuickLookCoordinator.shared.togglePreview(items: items)
            },
            onCopy: { [weak self] in
                self?.actions.copy(items, shelfID: shelfID)
            },
            onCopyToFolder: { [weak self] in
                self?.actions.copyToChosenFolder(items, shelfID: shelfID)
            },
            onPaste: { [weak self] in
                self?.pasteClipboard(into: shelfID)
            },
            onToggleMoveMode: { [weak self] isMove in
                self?.store.setMovesOnDragOut(isMove, for: shelfID)
            },
            onSetColor: { [weak self] color in
                self?.store.setColor(color, for: shelfID)
            },
            onTogglePin: { [weak self] in
                guard let self, let current = self.store.shelf(id: shelfID) else { return }
                self.store.setPinned(!current.isPinned, for: shelfID)
            },
            onDock: { [weak self] in
                guard let self, let panel = self.floatingPanels[shelfID] else { return }
                self.store.setDockEdge(panel.nearestDockEdge(), for: shelfID)
            },
            onClearOrClose: { [weak self] in
                guard let self, let current = self.store.shelf(id: shelfID) else { return }
                if current.isEmpty { self.store.closeShelf(shelfID) } else { self.store.clearShelf(shelfID) }
            },
            onOpenPreferences: { [weak self] in
                self?.openPreferences()
            },
            imageEntries: { [weak self] in self?.actions.paletteImages(for: shelfID, items: items) ?? [] },
            otherEntries: { [weak self] in
                self?.actions.paletteOthers(for: shelfID, items: items) {
                    self?.floatingPanels[shelfID].flatMap { panel in
                        panel.contentView.map { ($0, panel.convertFromScreen(panel.cardFrame)) }
                    }
                } ?? []
            },
            optionEntries: { [weak self] in self?.actions.paletteOptions(for: shelfID) ?? [] }
        )
        let palette = ShelfActionPalettePanel(
            shelf: shelf,
            items: items,
            movesOnDragOut: movesOnDragOut(shelf),
            anchorCardRect: anchorCardRect,
            callbacks: callbacks,
            onDismiss: { [weak self] in self?.activePalette = nil }
        )
        activePalette = palette
        palette.present()
    }
}
