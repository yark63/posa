import AppKit
import Foundation
import WidgetKit

/// Application entry coordinator for Posa: connects lifecycle, triggers, preferences,
/// `ShelfWindowCoordinator`, and `ExternalInputRouter`.
@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    /// The running app, for the Shortcuts actions.
    public private(set) static weak var shared: AppDelegate?

    public enum Command: Sendable { case newShelf, clipboard, reopen }

    public enum IncomingFile: Sendable {
        case reference(URL)
        case data(Data, name: String)
    }

    private let store = ShelfStore()
    private let preferences = PreferencesStore()
    private let hotKeyManager = GlobalHotKeyManager()
    private let shakeMonitor = MouseShakeMonitor()
    private let recentArchive = RecentShelvesArchive()

    private lazy var actions = ShelfActionController(store: store, preferences: preferences)
    private lazy var windows = ShelfWindowCoordinator(store: store, preferences: preferences, actions: actions)
    private lazy var externalInput = ExternalInputRouter(
        store: store,
        preferredAnchor: { [weak self] in self?.windows.preferredAnchor() ?? NSEvent.mouseLocation },
        onAddItems: { [weak self] items, anchor in self?.windows.add(items, near: anchor) },
        onPerform: { [weak self] command in self?.perform(command) },
        onReopenRecent: { [weak self] id in self?.windows.reopenRecentShelf(id) }
    )

    private var statusBarController: StatusBarController?
    private var preferencesController: PreferencesWindowController?
    private var guideController: QuickGuideWindowController?
    private var widgetRefresh: Task<Void, Never>?
    private var folderWatchers: [WatchedFolder: FolderWatcher] = [:]
    private var watchedShelves: [URL: UUID] = [:]
    private var updateController: UpdateController?

    // MARK: - Lifecycle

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
        windows.onOpenPreferences = { [weak self] tab in self?.openPreferences(tab: tab) }
        windows.setupNotchPanels()
        applyPreferences()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScreenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(handleVolumeChange), name: name, object: nil)
        }
        NSApp.servicesProvider = self
        if isFirstLaunch { openGuide() }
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
        // Then what no shelf refers to any more: replaced results, duplicates
        purgeLeftoverTemporaryFiles()
    }

    // MARK: - External Entry Points (Shortcuts, URL scheme, Finder Services)

    public func application(_ application: NSApplication, open urls: [URL]) {
        externalInput.handleOpenURLs(urls)
    }

    public func perform(_ command: Command) {
        switch command {
        case .newShelf: windows.openNewFloatingShelf(near: windows.preferredAnchor())
        case .clipboard: windows.ingestClipboardToShelf()
        case .reopen: windows.performUndo()
        }
    }

    public func receive(_ files: [IncomingFile]) {
        externalInput.receive(files)
    }

    public var currentShelfFiles: [URL] {
        externalInput.currentShelfFiles
    }

    /// Finder service "Ajouter à Posa" (right-click > Services).
    @objc func addToPosa(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        if let message = externalInput.handleFinderService(pasteboard) {
            error.pointee = message as NSString
        }
    }

    // MARK: - Wiring

    private func setupStore() {
        store.restoreRecentShelves(recentArchive.load())
        store.onChange = { [weak self] in
            guard let self else { return }
            self.windows.syncAllPanels()
            if self.recentArchive.save(self.store.shelvesToArchive) { self.refreshWidgets() }
        }
    }

    private func setupActions() {
        actions.panelProvider = { [weak self] in self?.windows.floatingPanel(for: $0) }
        actions.onOpenPreferences = { [weak self] in self?.openPreferences(tab: .actions) }
        actions.onPasteRequested = { [weak self] in self?.windows.pasteClipboard(into: $0) }
        actions.onDockRequested = { [weak self] id in
            guard let self, let panel = self.windows.floatingPanel(for: id) else { return }
            self.store.setDockEdge(panel.nearestDockEdge(), for: id)
        }
        actions.onExpandRequested = { [weak self] id in
            let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
            self?.windows.convertNotchToFloating(
                shelfID: id, anchor: NSPoint(x: NSEvent.mouseLocation.x, y: (screen?.visibleFrame.maxY ?? NSEvent.mouseLocation.y) - 12)
            )
        }
        actions.onResults = { [weak self] items, shelfID, replaced in
            guard let self else { return }
            // Dropped on an instant action: the shelf was only waiting for the result
            if let replaced, let shelf = self.store.shelf(id: shelfID) {
                let done = shelf.items.filter { $0.fileURL.map(replaced.contains) ?? false }
                self.store.forgetItems(Set(done.map(\.id)), from: shelfID)
                self.store.addItems(items, to: shelfID)
                return
            }
            self.windows.openShelf(with: items, near: self.windows.anchor(beside: shelfID))
        }
        actions.onSplit = { [weak self] items, shelfID in
            guard let self else { return }
            let anchor = self.windows.anchor(beside: shelfID)
            self.store.forgetItems(Set(items.map(\.id)), from: shelfID)
            self.windows.openShelf(with: items, near: anchor)
        }
    }

    private func setupStatusBar() {
        let controller = StatusBarController()
        controller.canUndoProvider = { [weak self] in self?.store.canUndo ?? false }
        controller.shortcutProvider = { [weak self] in self?.preferences.shortcut(for: $0) }
        controller.onNewFloatingShelf = { [weak self] in
            guard let self else { return }
            self.windows.openNewFloatingShelf(near: self.windows.preferredAnchor())
        }
        controller.onForgetRecentShelf = { [weak self] in self?.store.forgetRecentShelf($0) }
        controller.onClipboardToShelf = { [weak self] in self?.windows.ingestClipboardToShelf() }
        controller.onReopenLastShelf = { [weak self] in self?.windows.performUndo() }
        controller.recentShelvesProvider = { [weak self] in self?.store.recentShelves ?? [] }
        controller.activeShelfCountProvider = { [weak self] in self?.store.shelves.count ?? 0 }
        controller.onReopenRecentShelf = { [weak self] in self?.windows.reopenRecentShelf($0) }
        controller.onClearRecentShelves = { [weak self] in
            self?.store.clearRecentShelves()
            self?.recentArchive.forgetDamagedCopy()
        }
        controller.onClearPinnedShelves = { [weak self] in
            self?.store.clearPinnedShelves()
            self?.recentArchive.forgetDamagedCopy()
        }
        controller.onOpenGuide = { [weak self] in self?.openGuide() }
        controller.onOpenPreferences = { [weak self] in self?.openPreferences() }
        controller.pendingUpdateProvider = { [weak self] in self?.updateController?.pendingVersion }
        controller.onInstallUpdate = { [weak self] in self?.updateController?.check() }
        controller.onQuit = { NSApp.terminate(nil) }
        controller.onDropItems = { [weak self] items, anchor in self?.windows.add(items, near: anchor) }
        statusBarController = controller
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
                self.windows.openNewFloatingShelf(near: self.windows.preferredAnchor())
            case .clipboardToShelf:
                self.windows.ingestClipboardToShelf()
            case .reopenLastShelf:
                self.windows.performUndo()
            case .focusShelf:
                self.windows.focusNextShelf()
            case .closeAllShelves:
                self.store.shelves.map(\.id).forEach(self.store.closeShelf)
            case .toggleDocking:
                self.windows.toggleDocking()
            }
        }
    }

    private func applyPreferences() {
        preferences.onChange = { [weak self] in self?.applyPreferences() }
        shakeMonitor.onShakeDetected = { [weak self] in self?.windows.summonFloatingShelf(near: $0) }
        hotKeyManager.register(preferences.shortcuts)
        shakeMonitor.configure(
            shakeEnabled: preferences.shakeTriggerEnabled,
            sensitivity: preferences.shakeSensitivity,
            modifier: preferences.dragModifier,
            ignoredApps: preferences.ignoredApps
        )

        if preferences.notchTriggerEnabled {
            if windows.notchPanels.isEmpty { windows.setupNotchPanels() }
        } else {
            windows.teardownNotchPanels()
            if let shelf = store.notchShelf() {
                windows.convertNotchToFloating(shelfID: shelf.id, anchor: windows.preferredAnchor())
            }
        }

        statusBarController?.setIcon(preferences.menuBarIcon)
        windows.updateFloatingOptions()
        windows.syncNotchPanels()
        syncFolderWatchers()
    }

    // MARK: - Watched Folders & Secondary Windows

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

    /// A disk came or went: the folders watched on it are opened again. What it already held does not count as new.
    @objc private func handleVolumeChange(_ notification: Notification) {
        guard let volume = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
        let concerned = folderWatchers.keys.filter { Self.isFolder($0.url, on: volume) }
        for folder in concerned { folderWatchers.removeValue(forKey: folder)?.stop() }
        syncFolderWatchers()
    }

    static func isFolder(_ folder: URL, on volume: URL) -> Bool {
        folder.standardizedFileURL.path == volume.standardizedFileURL.path || PasteboardIngester.isInside(volume, folder)
    }

    /// Maximum simultaneous shelves opened by a single watched-folder burst when `separateShelves` is enabled.
    static let maxSeparateWatchedShelves = 5

    /// Splits a burst of watched-folder items into shelf batches: one per file up to the cap, grouped into one shelf above it.
    static func watchedFolderBatches(for items: [ShelfItem], separateShelves: Bool) -> [[ShelfItem]] {
        guard !items.isEmpty else { return [] }
        if separateShelves && items.count <= maxSeparateWatchedShelves {
            return items.map { [$0] }
        }
        return [items]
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
            for batch in Self.watchedFolderBatches(for: items, separateShelves: true) {
                windows.openShelf(
                    with: batch,
                    near: windows.anchor(for: position),
                    name: batch.count > 1 ? folder.url.lastPathComponent : nil,
                    mayFocus: false
                )
            }
            return
        }
        let shelf = windows.openShelf(with: items, near: windows.anchor(for: position), name: folder.url.lastPathComponent, mayFocus: false)
        watchedShelves[folder.url] = shelf.id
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
            takenShortcuts: { [weak self] in self?.hotKeyManager.takenElsewhere ?? [] },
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

    @objc private func handleScreenParametersChanged() {
        windows.setupNotchPanels()
        windows.replaceEdgeTabs()
    }

    /// Several changes in a row ask for one refresh only.
    private func refreshWidgets() {
        widgetRefresh?.cancel()
        widgetRefresh = Task {
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { WidgetCenter.shared.reloadTimelines(ofKind: "dev.yark63.posa.recent") }
        }
    }

    /// At launch, since a crash can leave results and clipboard files behind, and on quit. Only its private folder is emptied,
    /// and never while another copy of Posa is using it.
    private func purgeLeftoverTemporaryFiles() {
        guard let identifier = Bundle.main.bundleIdentifier,
              NSRunningApplication.runningApplications(withBundleIdentifier: identifier).allSatisfy({ $0 == .current }) else { return }
        try? FileManager.default.removeItem(at: PasteboardIngester.defaultTempDirectory())
    }
}
