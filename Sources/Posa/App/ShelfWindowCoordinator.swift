import AppKit
import Foundation

/// Owns all shelf windows (`FloatingShelfPanel`, `EdgeDockPanel`, `NotchShelfPanel`, `ShelfActionPalettePanel`)
/// and synchronizes them with `ShelfStore` using explicit per-shelf presentation parameters.
@MainActor
final class ShelfWindowCoordinator {
    struct PresentationRequest: Equatable {
        var anchor: NSPoint?
        var appearInstant: Bool = false
        var fromEdge: DockEdge? = nil
    }

    private let store: ShelfStore
    private let preferences: PreferencesStore
    private let actions: ShelfActionController

    private(set) var floatingPanels: [UUID: FloatingShelfPanel] = [:]
    private(set) var edgePanels: [UUID: EdgeDockPanel] = [:]
    private(set) var notchPanels: [NotchShelfPanel] = []
    private(set) var activePalette: ShelfActionPalettePanel?
    /// Scoped per-shelf presentation parameters consumed once by `syncAllPanels()` (never leaks across shelves).
    private var pendingPresentations: [UUID: PresentationRequest] = [:]

    var onOpenPreferences: ((PreferencesWindowController.Tab?) -> Void)?

    init(store: ShelfStore, preferences: PreferencesStore, actions: ShelfActionController) {
        self.store = store
        self.preferences = preferences
        self.actions = actions
    }

    // MARK: - Scoped presentation parameters

    private func withPresentation<T>(_ request: PresentationRequest, for shelfID: UUID, _ body: () -> T) -> T {
        pendingPresentations[shelfID] = request
        defer { pendingPresentations.removeValue(forKey: shelfID) }
        return body()
    }

    // MARK: - Options & Anchors

    func movesOnDragOut(_ shelf: Shelf?) -> Bool {
        shelf?.movesOnDragOut ?? preferences.movesOnDragOut
    }

    func panelOptions(for shelf: Shelf) -> FloatingShelfPanel.Options {
        var options = FloatingShelfPanel.Options()
        options.movesOnDragOut = movesOnDragOut(shelf)
        options.docksOnDoubleClick = !preferences.ignoresEdgeDoubleClick
        options.snapsToEdges = preferences.snapsToEdges
        options.collapsesOnClickOutside = preferences.collapsesOnClickOutside
        options.showsList = preferences.showsList
        options.instantActions = preferences.instantActions
        return options
    }

    func updateFloatingOptions() {
        for shelf in store.shelves {
            floatingPanels[shelf.id]?.options = panelOptions(for: shelf)
        }
    }

    func floatingPanel(for shelfID: UUID) -> FloatingShelfPanel? {
        floatingPanels[shelfID]
    }

    func anchor(beside shelfID: UUID) -> NSPoint {
        var anchor = NSEvent.mouseLocation
        if let card = floatingPanels[shelfID]?.cardFrame, let visible = floatingPanels[shelfID]?.cardScreen?.visibleFrame {
            let step = card.width / 2 + Tokens.Layout.floatingSquareSize / 2 + 16
            let fitsRight = card.midX + step + Tokens.Layout.floatingSquareSize / 2 <= visible.maxX
            anchor = NSPoint(x: card.midX + (fitsRight ? step : -step), y: card.maxY - Tokens.Layout.floatingSquareSize / 2)
        }
        return anchor
    }

    /// Where a shelf opened from the keyboard or the menu goes, on the screen under the pointer.
    func preferredAnchor() -> NSPoint {
        anchor(for: preferences.newShelfPosition)
    }

    func anchor(for position: NewShelfPosition) -> NSPoint {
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

    // MARK: - Notch Panels

    func setupNotchPanels() {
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

    func teardownNotchPanels() {
        for panel in notchPanels {
            panel.orderOut(nil)
        }
        notchPanels.removeAll(keepingCapacity: false)
    }

    func syncNotchPanels() {
        let notchShelf = store.notchShelf()
        for panel in notchPanels {
            panel.movesOnDragOut = movesOnDragOut(notchShelf)
            panel.update(with: notchShelf)
        }
    }

    func convertNotchToFloating(shelfID: UUID, anchor: NSPoint) {
        let request = PresentationRequest(anchor: anchor)
        withPresentation(request, for: shelfID) {
            store.setPresentation(.floating, for: shelfID)
        }
        if let shelf = store.shelf(id: shelfID) {
            ensureFloatingPanel(for: shelf, request: request)
        }
    }

    private func handleNotchDrop(_ items: [ShelfItem]) {
        if let existing = store.notchShelf() {
            store.addItems(items, to: existing.id)
        } else if notchPanels.isEmpty {
            // A promised file arrived after the notch was turned off
            openShelf(with: items, near: preferredAnchor(), mayFocus: false)
        } else {
            store.createShelf(items: items, presentation: .notch)
        }
    }

    // MARK: - Shelf Operations

    /// Mouse-shake: bring the most recent open shelf beside the cursor instantly so CoreDrag accepts drops on frame 0.
    /// Shelves parked on a screen edge stay there. A new shelf is created only when none is open.
    func summonFloatingShelf(near mouse: NSPoint) {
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
        openNewFloatingShelf(near: beside(Tokens.Layout.floatingWidth), appearInstant: true)
        if let new = store.shelves.last(where: { $0.presentation == .floating && $0.isEmpty }) {
            offerInstantActions(on: new.id)
        }
    }

    @discardableResult
    func openShelf(
        with items: [ShelfItem],
        near anchor: NSPoint,
        name: String? = nil,
        appearInstant: Bool = false,
        mayFocus: Bool = true
    ) -> Shelf {
        let id = UUID()
        let shelf = withPresentation(PresentationRequest(anchor: anchor, appearInstant: appearInstant), for: id) {
            store.createShelf(id: id, items: items, presentation: .floating, name: name, sortOrder: preferences.defaultSort)
        }
        if preferences.colorsNewShelves {
            let used = store.shelves.compactMap(\.color)
            store.setColor(ShelfColor.allCases.min { a, b in used.count { $0 == a } < used.count { $0 == b } }, for: shelf.id)
        }
        if mayFocus, preferences.focusesNewShelf { floatingPanels[shelf.id]?.makeKey() }
        return shelf
    }

    func openNewFloatingShelf(near anchor: NSPoint, appearInstant: Bool = false) {
        // Reuse an already-open empty floating shelf near the user instead of spawning clutter
        if let empty = store.shelves.first(where: { $0.presentation == .floating && $0.isEmpty }) {
            let request = PresentationRequest(anchor: anchor, appearInstant: appearInstant)
            withPresentation(request, for: empty.id) {
                store.setDockEdge(nil, for: empty.id)
            }
            if let panel = floatingPanels[empty.id] {
                panel.recenter(near: anchor, animated: !appearInstant)
            } else {
                ensureFloatingPanel(for: empty, request: request)
            }
            return
        }

        openShelf(with: [], near: anchor, appearInstant: appearInstant)
    }

    private var openTarget: Shelf? {
        let candidates = store.shelves.filter { $0.presentation == .floating && $0.dockEdge == nil }
        return candidates.last { $0.isEmpty } ?? (preferences.addTarget == .openShelf ? candidates.last : nil)
    }

    /// Content that arrives from outside a shelf: menu bar icon, clipboard, Finder service.
    func add(_ items: [ShelfItem], near anchor: NSPoint) {
        guard !items.isEmpty else { return }
        if let target = openTarget {
            store.addItems(items, to: target.id)
            floatingPanels[target.id]?.orderFrontRegardless()
        } else {
            openShelf(with: items, near: anchor)
        }
    }

    func pasteClipboard(into shelfID: UUID) {
        let items = PasteboardIngester.extractItems(from: .general)
        if items.isEmpty { NSSound.beep() } else { store.addItems(items, to: shelfID) }
    }

    func ingestClipboardToShelf() {
        // Strictly on-demand read of NSPasteboard.general (zero background clipboard monitoring)
        let items = PasteboardIngester.extractItems(from: .general)
        guard !items.isEmpty else {
            NSSound.beep()
            return
        }
        add(items, near: preferredAnchor())
    }

    func focusNextShelf() {
        let open = store.shelves.compactMap { floatingPanels[$0.id] }
        guard !open.isEmpty else {
            NSSound.beep()
            return
        }
        let next = open.firstIndex { $0.isKeyWindow }.map { ($0 + 1) % open.count } ?? open.count - 1
        open[next].orderFrontRegardless()
        open[next].makeKey()
    }

    func toggleDocking() {
        let floating = store.shelves.filter { $0.presentation == .floating }
        let out = floating.filter { $0.dockEdge == nil }
        if out.isEmpty {
            floating.forEach { store.setDockEdge(nil, for: $0.id) }
        } else {
            for shelf in out { store.setDockEdge(floatingPanels[shelf.id]?.nearestDockEdge() ?? .right, for: shelf.id) }
        }
    }

    func performUndo() {
        guard let result = store.undo(isAvailable: Self.isStillThere) else {
            if store.canUndo { showNothingToReopen() }
            return
        }
        switch result {
        case .reopenedShelf(let shelf):
            ensureFloatingPanel(for: shelf, request: PresentationRequest(anchor: NSEvent.mouseLocation))
        case .restoredItem(_, let shelfID):
            floatingPanels[shelfID]?.orderFrontRegardless()
        }
    }

    func reopenRecentShelf(_ id: UUID) {
        if let reopened = store.reopenRecentShelf(id, isAvailable: Self.isStillThere) {
            floatingPanels[reopened.id]?.recenter(near: NSEvent.mouseLocation, animated: false)
        } else {
            showNothingToReopen()
        }
    }

    private static func isStillThere(_ item: ShelfItem) -> Bool {
        guard let url = item.fileURL else { return true }
        return FileManager.default.fileExists(atPath: url.path)
    }

    private func showNothingToReopen() {
        let alert = NSAlert()
        alert.messageText = "Impossible de rouvrir cette étagère"
        alert.informativeText = "Ses fichiers ont été déplacés ou supprimés, ou leur disque n'est pas branché."
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    // MARK: - Panel Synchronization & Memory Hygiene

    func syncAllPanels() {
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
                // Docked on screen edge: glide floating square into the edge and present quiet 13×58 tab
                let referenceMidY = floatingPanels[shelf.id]?.cardFrame.midY ?? (NSScreen.main?.visibleFrame.midY ?? 400)
                let referenceScreen = floatingPanels[shelf.id]?.cardScreen ?? NSScreen.main ?? NSScreen.screens.first

                if let floating = floatingPanels.removeValue(forKey: shelf.id) {
                    floating.dismissAnimated(towardEdge: edge) {}
                }

                if edgePanels[shelf.id] == nil, let screen = referenceScreen {
                    let tab = EdgeDockPanel(
                        shelfID: shelf.id, edge: edge, screen: screen, midY: freeTabMidY(
                            near: referenceMidY, edge: edge, screen: screen, among: Array(edgePanels.values)
                        )
                    )
                    tab.onUndock = { [weak self] in
                        self?.store.setDockEdge(nil, for: shelf.id)
                    }
                    tab.onDropItems = { [weak self] items in
                        self?.dropped(items, on: shelf.id)
                        self?.store.setDockEdge(nil, for: shelf.id)
                    }
                    edgePanels[shelf.id] = tab
                    tab.presentAnimated()
                }
            } else {
                // Undocked floating square: tear down edge tab if present and glide back out from that edge
                var request = pendingPresentations.removeValue(forKey: shelf.id) ?? PresentationRequest()
                if let tab = edgePanels.removeValue(forKey: shelf.id) {
                    let edgeOffset: CGFloat = (tab.edge == .right) ? -(Tokens.Layout.floatingWidth / 2 + 16) : (Tokens.Layout.floatingWidth / 2 + 16)
                    request.anchor = NSPoint(x: tab.frame.midX + edgeOffset, y: tab.frame.midY)
                    request.fromEdge = tab.edge
                    tab.orderOut(nil)
                }

                if let existing = floatingPanels[shelf.id] {
                    existing.options = panelOptions(for: shelf)
                    existing.update(with: shelf)
                } else {
                    ensureFloatingPanel(for: shelf, request: request)
                }
            }
        }

        // Dismiss any shelf action palette whose floating shelf was closed or docked (e.g. global "Close all shelves")
        if let palette = activePalette, floatingPanels[palette.shelfID] == nil {
            palette.dismiss()
            activePalette = nil
        }

        syncNotchPanels()

        // Purge Quick Look & thumbnail caches when no shelf is open -> keeps idle RAM minimal
        if store.shelves.isEmpty {
            QuickLookCoordinator.shared.closeIfVisible()
            ThumbnailLoader.shared.purgeCache()
        }
    }

    /// Screens were unplugged, moved or resized: each tab goes back to its edge, on its own screen or else on the main one.
    func replaceEdgeTabs() {
        var placed: [EdgeDockPanel] = []
        for tab in edgePanels.values.sorted(by: { $0.heightRatio > $1.heightRatio }) {
            guard let screen = NSScreen.screens.first(where: { $0.displayID == tab.displayID }) ?? NSScreen.screens.first else { return }
            let wanted = screen.visibleFrame.minY + tab.heightRatio * screen.visibleFrame.height
            tab.move(to: screen, midY: freeTabMidY(near: wanted, edge: tab.edge, screen: screen, among: placed))
            placed.append(tab)
        }
    }

    // MARK: - Private helpers

    private func offerInstantActions(on id: UUID) {
        guard NSEvent.pressedMouseButtons & 1 == 1 else { return }
        floatingPanels[id]?.offerInstantActions()
    }

    /// Two shelves docked at the same height get their tabs one above the other.
    private func freeTabMidY(near midY: CGFloat, edge: DockEdge, screen: NSScreen, among tabs: [EdgeDockPanel]) -> CGFloat {
        let step = Tokens.Layout.edgeTabHeight + 8
        let taken = tabs.filter { $0.edge == edge && screen.frame.intersects($0.frame) }.map(\.frame.midY)
        for index in 0..<24 {
            let offset = CGFloat((index + 1) / 2) * step * (index.isMultiple(of: 2) ? 1 : -1)
            let candidate = midY + offset
            guard screen.visibleFrame.insetBy(dx: 0, dy: step).minY...screen.visibleFrame.maxY - step ~= candidate || index == 0 else { continue }
            if !taken.contains(where: { abs($0 - candidate) < step }) { return candidate }
        }
        return midY
    }

    private func ensureFloatingPanel(for shelf: Shelf, request: PresentationRequest) {
        if let existing = floatingPanels[shelf.id] {
            existing.update(with: shelf)
            existing.orderFrontRegardless()
            return
        }

        let panel = FloatingShelfPanel(shelf: shelf, anchorPoint: request.anchor)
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
        if request.appearInstant {
            panel.presentImmediatelyForDrop()
        } else {
            panel.presentAnimated(fromEdge: request.fromEdge)
        }
    }

    private func runInstantAction(_ action: FileAction, on items: [ShelfItem], shelfID: UUID) {
        // The files land in a shelf first, so nothing is lost if the action fails
        let target = store.shelf(id: shelfID)?.id ?? openShelf(with: items, near: preferredAnchor(), mayFocus: false).id
        store.addItems(items, to: target)
        actions.perform(action, on: items, shelfID: target, replacesContent: true)
    }

    private func dropped(_ items: [ShelfItem], on shelfID: UUID) {
        guard let wasEmpty = store.shelf(id: shelfID)?.isEmpty else {
            // Closed while Photos or Mail was still writing the file: it gets a shelf of its own
            openShelf(with: items, near: preferredAnchor(), mayFocus: false)
            return
        }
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

    func togglePalette(for shelfID: UUID, items: [ShelfItem], anchorCardRect: NSRect) {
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
                self?.onOpenPreferences?(nil)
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
        palette.openerRect = floatingPanels[shelfID]?.menuButtonFrame
        activePalette = palette
        palette.present()
    }
}
