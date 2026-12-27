import Foundation

/// Screen edge where a floating shelf can quietly dock into a 10x54 pt frosted tab.
public enum DockEdge: String, Equatable, Sendable {
    case left
    case right
}

/// Visual presentation mode of a shelf.
public enum ShelfPresentation: String, Equatable, Sendable {
    case floating
    case notch
}

/// A single shelf holding reference-only items.
public struct Shelf: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var items: [ShelfItem]
    public let createdAt: Date
    public var closedAt: Date?
    public var dockEdge: DockEdge?
    public var presentation: ShelfPresentation
    public var customName: String?
    public var color: ShelfColor?
    /// Pinned shelves stay in the menu bar list until unpinned.
    public var isPinned = false
    /// Stays on the desktop where it was opened instead of following the user everywhere.
    public var staysOnOneSpace = false
    public var sortOrder = ShelfSort.dateAdded
    /// `nil` follows the general settings.
    public var movesOnDragOut: Bool?
    public var closeAfterDragOut: CloseAfterDragOut?

    public init(
        id: UUID = UUID(),
        items: [ShelfItem] = [],
        createdAt: Date = Date(),
        closedAt: Date? = nil,
        dockEdge: DockEdge? = nil,
        presentation: ShelfPresentation = .floating
    ) {
        self.id = id
        self.items = items
        self.createdAt = createdAt
        self.closedAt = closedAt
        self.dockEdge = dockEdge
        self.presentation = presentation
    }

    public var isEmpty: Bool {
        items.isEmpty
    }

    public var totalBytes: Int64 {
        items.reduce(0) { $0 + $1.byteSize }
    }

    /// "Photos et 3 autres", used where a shelf needs a name (recent shelves menu).
    public var summaryTitle: String {
        if let customName { return customName }
        guard let first = items.first else { return formattedCount }
        switch items.count {
        case 1: return first.displayName
        case 2: return "\(first.displayName) et 1 autre"
        default: return "\(first.displayName) et \(items.count - 1) autres"
        }
    }

    /// Title under the pile: chosen name, single file name, or what the shelf holds ("3 images").
    public var displayTitle: String {
        if let customName { return customName }
        return items.count == 1 ? items[0].displayName : contentLabel
    }

    /// Same without the extension of a single file, for narrow places where it would eat the name.
    public var shortTitle: String {
        guard customName == nil, items.count == 1, case .file(_, false, _) = items[0].kind else { return displayTitle }
        return (items[0].displayName as NSString).deletingPathExtension
    }

    private var contentLabel: String {
        guard items.count > 1 else { return formattedCount }
        if items.allSatisfy(\.isImageFile) { return "\(items.count) images" }
        if items.allSatisfy(\.isDirectory) { return "\(items.count) dossiers" }
        if items.allSatisfy({ $0.fileExtensionLabel == "PDF" }) { return "\(items.count) PDF" }
        return formattedCount
    }

    public var formattedCount: String {
        switch items.count {
        case 0:
            return "Étagère vide"
        case 1:
            return "1 élément"
        default:
            return "\(items.count) éléments"
        }
    }

    public var formattedSize: String {
        Self.formatBytes(totalBytes, isPartial: items.contains(where: \.sizeIsPartial))
    }

    /// Compact footer metadata line matching DESIGN.md ("14,2 Mo · Espace").
    public var footerMetaLine: String {
        if items.isEmpty {
            return "Dépose ici"
        }
        if totalBytes > 0 {
            return "\(formattedSize) · Espace"
        }
        return "Espace pour aperçu"
    }

    /// Compact 1-line notch badge matching DESIGN.md ("3 · 14,2 Mo").
    public var notchSummary: String {
        if items.isEmpty {
            return "Déposer"
        }
        if totalBytes > 0 {
            return "\(items.count) · \(formattedSize)"
        }
        return formattedCount
    }

    /// `isPartial`: a huge folder was not counted to the end.
    public static func formatBytes(_ bytes: Int64, isPartial: Bool = false, locale: Locale = Locale(identifier: "fr_FR")) -> String {
        (isPartial ? "+ de " : "") + max(0, bytes).formatted(.byteCount(style: .file).locale(locale))
    }
}

/// Undoable shelf action supporting `Cmd+Z` / Reopen Last Shelf.
public enum ShelfUndoAction: Equatable, Sendable {
    case reopenShelf(Shelf)
    case restoreItem(item: ShelfItem, shelfID: UUID, index: Int)
}

/// Result returned when `ShelfStore.undo()` succeeds.
public enum ShelfUndoResult: Equatable, Sendable {
    case reopenedShelf(Shelf)
    case restoredItem(item: ShelfItem, shelfID: UUID)
}

/// Central, reference-only in-memory store for all active Posa shelves and the undo/reopen stack.
/// Zero disk persistence of user file contents; never deletes or modifies user originals.
@MainActor
public final class ShelfStore {
    public private(set) var shelves: [Shelf] = []
    public private(set) var undoStack: [ShelfUndoAction] = []

    public let maxUndoDepth: Int
    private let tempCleanupHandler: @MainActor (URL) -> Void

    /// Lightweight change listener (avoids Combine overhead to stay ultra-light on RAM).
    public var onChange: (() -> Void)?
    /// Files already dragged out of each open shelf, kept in memory only.
    private var takenOut: [UUID: Set<UUID>] = [:]

    public init(
        maxUndoDepth: Int = 15,
        tempCleanupHandler: @escaping @MainActor (URL) -> Void = { url in
            try? FileManager.default.removeItem(at: url)
        }
    ) {
        self.maxUndoDepth = max(1, maxUndoDepth)
        self.tempCleanupHandler = tempCleanupHandler
    }

    public var canUndo: Bool {
        !undoStack.isEmpty
    }

    public func shelf(id: UUID) -> Shelf? {
        shelves.first { $0.id == id }
    }

    public func notchShelf() -> Shelf? {
        shelves.first { $0.presentation == .notch }
    }

    /// Creates a new shelf, deduplicating initial items.
    @discardableResult
    public func createShelf(
        id: UUID = UUID(),
        items: [ShelfItem] = [],
        presentation: ShelfPresentation = .floating,
        name: String? = nil,
        sortOrder: ShelfSort = .dateAdded
    ) -> Shelf {
        var shelf = Shelf(id: id, items: deduplicate(items), presentation: presentation)
        shelf.customName = name
        shelf.sortOrder = sortOrder
        if sortOrder != .dateAdded { shelf.items = sortOrder.sorted(shelf.items) }
        shelves.append(shelf)
        onChange?()
        return shelf
    }

    /// Adds items to an existing shelf, ignoring exact duplicates already present on that shelf.
    /// Returns the number of items actually added.
    @discardableResult
    public func addItems(_ newItems: [ShelfItem], to shelfID: UUID) -> Int {
        guard let index = shelves.firstIndex(where: { $0.id == shelfID }) else {
            return 0
        }
        var existingKeys = Set(shelves[index].items.map(\.dedupKey))
        var addedCount = 0
        for item in newItems {
            if existingKeys.insert(item.dedupKey).inserted {
                shelves[index].items.append(item)
                addedCount += 1
            }
        }
        if addedCount > 0 {
            if shelves[index].sortOrder != .dateAdded {
                shelves[index].items = shelves[index].sortOrder.sorted(shelves[index].items)
            }
            onChange?()
        }
        return addedCount
    }

    /// Removes a single item reference from a shelf and records an undo entry.
    /// Never modifies or deletes original user files on disk.
    @discardableResult
    public func removeItem(_ itemID: UUID, from shelfID: UUID) -> ShelfItem? {
        guard let shelfIndex = shelves.firstIndex(where: { $0.id == shelfID }),
              let itemIndex = shelves[shelfIndex].items.firstIndex(where: { $0.id == itemID }) else {
            return nil
        }

        let removed = shelves[shelfIndex].items.remove(at: itemIndex)
        pushUndo(.restoreItem(item: removed, shelfID: shelfID, index: itemIndex))
        onChange?()
        return removed
    }

    /// Removes all items from a shelf and closes it.
    /// Non-empty shelves are pushed onto the undo stack so `Cmd+Z` can reopen them.
    public func closeShelf(_ shelfID: UUID) {
        guard let index = shelves.firstIndex(where: { $0.id == shelfID }) else {
            return
        }
        var closed = shelves.remove(at: index)
        takenOut[shelfID] = nil
        closed.closedAt = Date()
        if !closed.isEmpty {
            pushUndo(.reopenShelf(closed))
        }
        onChange?()
    }

    // MARK: - Shelf Settings

    public func rename(_ shelfID: UUID, to name: String?) {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        change(shelfID) { $0.customName = trimmed?.isEmpty == false ? trimmed : nil }
    }

    public func setColor(_ color: ShelfColor?, for shelfID: UUID) { change(shelfID) { $0.color = color } }
    public func setPinned(_ pinned: Bool, for shelfID: UUID) { change(shelfID) { $0.isPinned = pinned } }
    public func setMovesOnDragOut(_ moves: Bool?, for shelfID: UUID) { change(shelfID) { $0.movesOnDragOut = moves } }
    public func setCloseAfterDragOut(_ rule: CloseAfterDragOut?, for shelfID: UUID) { change(shelfID) { $0.closeAfterDragOut = rule } }
    public func setStaysOnOneSpace(_ stays: Bool, for shelfID: UUID) { change(shelfID) { $0.staysOnOneSpace = stays } }

    public func sort(_ shelfID: UUID, by order: ShelfSort) {
        change(shelfID) {
            $0.sortOrder = order
            $0.items = order.sorted($0.items)
        }
    }

    private func change(_ shelfID: UUID, _ edit: (inout Shelf) -> Void) {
        guard let index = shelves.firstIndex(where: { $0.id == shelfID }) else { return }
        let before = shelves[index]
        edit(&shelves[index])
        if shelves[index] != before { onChange?() }
    }

    /// Empties a shelf but keeps it open. `Cmd+Z` or the recent list brings the content back in its own shelf.
    public func clearShelf(_ shelfID: UUID) {
        guard let index = shelves.firstIndex(where: { $0.id == shelfID }), !shelves[index].isEmpty else { return }
        var content = Shelf(items: shelves[index].items, createdAt: shelves[index].createdAt, closedAt: Date())
        content.customName = shelves[index].customName
        shelves[index].items = []
        pushUndo(.reopenShelf(content))
        onChange?()
    }

    /// Files were moved or renamed on purpose: every shelf, open or recent, follows them.
    public func relocate(_ moves: [URL: URL]) {
        guard !moves.isEmpty else { return }
        let byPath = Dictionary(moves.map { ($0.key.standardizedFileURL.path, $0.value) }, uniquingKeysWith: { $1 })
        func follow(_ item: ShelfItem) -> ShelfItem {
            guard case .file(let url, let isDirectory, let isManagedTemporary) = item.kind,
                  let target = byPath[url.standardizedFileURL.path] else { return item }
            return ShelfItem(
                id: item.id,
                // Once the user has filed a result somewhere, Posa must never clean it up.
                // Only renamed, it is still in Posa's folder, emptied on quit: it stays temporary.
                kind: .file(
                    url: target, isDirectory: isDirectory,
                    isManagedTemporary: isManagedTemporary && PasteboardIngester.isInside(PasteboardIngester.defaultTempDirectory(), target)
                ),
                displayName: target.lastPathComponent, byteSize: item.byteSize, sizeIsPartial: item.sizeIsPartial, addedAt: item.addedAt
            )
        }
        for index in shelves.indices { shelves[index].items = shelves[index].items.map(follow) }
        undoStack = undoStack.map { action in
            switch action {
            case .reopenShelf(var shelf):
                shelf.items = shelf.items.map(follow)
                return .reopenShelf(shelf)
            case .restoreItem(let item, let shelfID, let index):
                return .restoreItem(item: follow(item), shelfID: shelfID, index: index)
            }
        }
        onChange?()
    }

    /// Drops references to files that left for good (moved out or trashed): there is nothing to undo.
    public func forgetItems(_ itemIDs: Set<UUID>, from shelfID: UUID) {
        change(shelfID) { $0.items.removeAll { itemIDs.contains($0.id) } }
    }

    /// Remembers what was dragged out. True once every file of the shelf left it, together or one by one.
    public func markTakenOut(_ itemIDs: Set<UUID>, from shelfID: UUID) -> Bool {
        guard let shelf = shelf(id: shelfID) else { return false }
        takenOut[shelfID, default: []].formUnion(itemIDs)
        return shelf.items.allSatisfy { takenOut[shelfID]?.contains($0.id) == true }
    }

    /// What quitting would lose: made or received by Posa, still on an open shelf, and never taken out.
    public var unsavedTemporaryItems: [ShelfItem] {
        var seen = Set<URL>()
        return shelves.flatMap { shelf in
            shelf.items.filter { item in
                guard let url = item.managedTemporaryURL, takenOut[shelf.id]?.contains(item.id) != true else { return false }
                return seen.insert(url).inserted
            }
        }
    }

    /// Switches a shelf between docked and undocked on a screen edge.
    public func setDockEdge(_ edge: DockEdge?, for shelfID: UUID) {
        guard let index = shelves.firstIndex(where: { $0.id == shelfID }) else {
            return
        }
        if shelves[index].dockEdge != edge {
            shelves[index].dockEdge = edge
            onChange?()
        }
    }

    /// Converts a shelf between `.notch` and `.floating` presentation.
    public func setPresentation(_ presentation: ShelfPresentation, for shelfID: UUID) {
        guard let index = shelves.firstIndex(where: { $0.id == shelfID }) else {
            return
        }
        if shelves[index].presentation != presentation {
            shelves[index].presentation = presentation
            if presentation == .notch {
                shelves[index].dockEdge = nil
            }
            onChange?()
        }
    }

    /// Reopens the most recently closed shelf or restores the most recently removed item (`Cmd+Z`), with only the items
    /// accepted by `isAvailable`. What has nothing left to show is skipped and stays in the list: its disk may come back.
    @discardableResult
    public func undo(isAvailable: (ShelfItem) -> Bool = { _ in true }) -> ShelfUndoResult? {
        guard let last = undoStack.lastIndex(where: {
            switch $0 {
            case .reopenShelf(let shelf): return shelf.items.contains(where: isAvailable)
            case .restoreItem(let item, _, _): return isAvailable(item)
            }
        }) else { return nil }
        let action = undoStack.remove(at: last)

        switch action {
        case .reopenShelf(var shelf):
            shelf.items = shelf.items.filter(isAvailable)
            shelf.dockEdge = nil
            shelf.closedAt = nil
            // The notch shows one shelf only, and can be turned off: reopened there, this one could stay invisible
            shelf.presentation = .floating
            shelves.append(shelf)
            onChange?()
            return .reopenedShelf(shelf)

        case .restoreItem(let item, let shelfID, let index):
            if let shelfIndex = shelves.firstIndex(where: { $0.id == shelfID }) {
                let targetIndex = min(index, shelves[shelfIndex].items.count)
                if !shelves[shelfIndex].items.contains(where: { $0.dedupKey == item.dedupKey }) {
                    shelves[shelfIndex].items.insert(item, at: targetIndex)
                }
                onChange?()
                return .restoredItem(item: item, shelfID: shelfID)
            } else {
                // Original shelf no longer exists: recreate a shelf with the restored item.
                let restoredShelf = Shelf(id: shelfID, items: [item], presentation: .floating)
                shelves.append(restoredShelf)
                onChange?()
                return .reopenedShelf(restoredShelf)
            }
        }
    }

    // MARK: - Recent Shelves

    /// Closed shelves, most recent first. They live in the undo stack, so `Cmd+Z` and the menu always agree.
    public var recentShelves: [Shelf] {
        undoStack.reversed().compactMap { action in
            if case .reopenShelf(let shelf) = action { return shelf }
            return nil
        }
    }

    /// Everything worth finding again after a relaunch, oldest first (open shelves count as just closed).
    public var shelvesToArchive: [Shelf] {
        recentShelves.reversed() + shelves.filter { !$0.isEmpty }
    }

    /// Called once at launch with the shelves of the previous session.
    public func restoreRecentShelves(_ recent: [Shelf]) {
        undoStack = recent.map { .reopenShelf($0) } + undoStack
        trimUndoStack()
    }

    /// Reopens one chosen recent shelf as a floating one, keeping only the items accepted by `isAvailable`.
    /// Returns `nil`, and keeps the shelf in the list, when nothing is left to show.
    @discardableResult
    public func reopenRecentShelf(_ id: UUID, isAvailable: (ShelfItem) -> Bool = { _ in true }) -> Shelf? {
        guard let index = undoStack.lastIndex(where: {
            if case .reopenShelf(let shelf) = $0 { return shelf.id == id }
            return false
        }), case .reopenShelf(var shelf) = undoStack[index] else { return nil }

        shelf.items = shelf.items.filter(isAvailable)
        guard !shelf.isEmpty else { return nil }
        undoStack.remove(at: index)
        shelf.dockEdge = nil
        shelf.closedAt = nil
        shelf.presentation = .floating
        shelves.append(shelf)
        onChange?()
        return shelf
    }

    /// Forgets the recent shelves, except pinned ones. Original files are never touched.
    public func clearRecentShelves() {
        forgetRecentShelves { !$0.isPinned }
    }

    public func clearPinnedShelves() {
        forgetRecentShelves { $0.isPinned }
    }

    public func forgetRecentShelf(_ id: UUID) {
        forgetRecentShelves { $0.id == id }
    }

    private func forgetRecentShelves(where matches: (Shelf) -> Bool) {
        let forgotten = undoStack.filter {
            if case .reopenShelf(let shelf) = $0 { return matches(shelf) }
            return false
        }
        undoStack.removeAll { forgotten.contains($0) }
        forgotten.forEach(cleanupEvictedUndoAction)
        onChange?()
    }

    /// Deletes ONLY Posa-managed temporary files (e.g., clipboard screenshots / text temp files)
    /// upon app termination. Original user files are never touched.
    public func cleanupAllManagedTemporaryFiles() {
        var managedURLs = Set<URL>()
        for shelf in shelves {
            for item in shelf.items {
                if let url = item.managedTemporaryURL {
                    managedURLs.insert(url)
                }
            }
        }
        for action in undoStack {
            switch action {
            case .reopenShelf(let shelf):
                for item in shelf.items {
                    if let url = item.managedTemporaryURL {
                        managedURLs.insert(url)
                    }
                }
            case .restoreItem(let item, _, _):
                if let url = item.managedTemporaryURL {
                    managedURLs.insert(url)
                }
            }
        }
        for url in managedURLs {
            tempCleanupHandler(url)
        }
    }

    // MARK: - Private

    private func pushUndo(_ action: ShelfUndoAction) {
        undoStack.append(action)
        trimUndoStack()
    }

    /// Pinned shelves never count towards the limit and are never evicted.
    private func trimUndoStack() {
        func isPinned(_ action: ShelfUndoAction) -> Bool {
            if case .reopenShelf(let shelf) = action { return shelf.isPinned }
            return false
        }
        var excess = undoStack.count { !isPinned($0) } - maxUndoDepth
        while excess > 0, let index = undoStack.firstIndex(where: { !isPinned($0) }) {
            cleanupEvictedUndoAction(undoStack.remove(at: index))
            excess -= 1
        }
    }

    private func cleanupEvictedUndoAction(_ action: ShelfUndoAction) {
        let activeKeys = currentlyReferencedTempURLs()
        let candidates: [URL]
        switch action {
        case .reopenShelf(let shelf):
            candidates = shelf.items.compactMap(\.managedTemporaryURL)
        case .restoreItem(let item, _, _):
            candidates = item.managedTemporaryURL.map { [$0] } ?? []
        }
        for url in candidates where !activeKeys.contains(url) {
            tempCleanupHandler(url)
        }
    }

    private func currentlyReferencedTempURLs() -> Set<URL> {
        var urls = Set<URL>()
        for shelf in shelves {
            for item in shelf.items {
                if let url = item.managedTemporaryURL {
                    urls.insert(url)
                }
            }
        }
        for action in undoStack {
            switch action {
            case .reopenShelf(let shelf):
                for item in shelf.items {
                    if let url = item.managedTemporaryURL {
                        urls.insert(url)
                    }
                }
            case .restoreItem(let item, _, _):
                if let url = item.managedTemporaryURL {
                    urls.insert(url)
                }
            }
        }
        return urls
    }

    private func deduplicate(_ items: [ShelfItem]) -> [ShelfItem] {
        var seen = Set<String>()
        var result: [ShelfItem] = []
        for item in items {
            if seen.insert(item.dedupKey).inserted {
                result.append(item)
            }
        }
        return result
    }
}
