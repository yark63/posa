import Foundation

/// Keeps the recent shelves across relaunches in one small local JSON file, readable by the user only.
/// Stores references (paths and web links), never file contents. Text snippets and Posa's temporary files are
/// left out: a snippet may hold a password, and temporary files are deleted on quit.
@MainActor
public final class RecentShelvesArchive {
    private struct Record: Codable {
        let id: UUID
        let createdAt: Date
        let closedAt: Date?
        let items: [Item]
        // Absent from files written by older versions
        var name: String?
        var color: ShelfColor?
        var pinned: Bool?
    }

    private struct Item: Codable {
        let name: String
        let url: URL
        let isDirectory: Bool
        let byteSize: Int64
    }

    private let fileURL: URL
    private var lastSaved: Data?

    public init(fileURL: URL = RecentShelvesArchive.defaultURL) {
        self.fileURL = fileURL
    }

    public nonisolated static var defaultURL: URL {
        URL.applicationSupportDirectory.appending(path: "Posa/recent-shelves.json")
    }

    /// Oldest first. A missing or damaged file simply means no recent shelves.
    public func load() -> [Shelf] {
        guard let data = try? Data(contentsOf: fileURL),
              let records = try? JSONDecoder().decode([Record].self, from: data) else { return [] }
        return records.compactMap { record in
            let items = record.items.compactMap(Self.shelfItem)
            guard !items.isEmpty else { return nil }
            var shelf = Shelf(id: record.id, items: items, createdAt: record.createdAt, closedAt: record.closedAt)
            shelf.customName = record.name
            shelf.color = record.color
            shelf.isPinned = record.pinned ?? false
            return shelf
        }
    }

    /// Returns `true` when the file really changed.
    @discardableResult
    public func save(_ shelves: [Shelf]) -> Bool {
        let records = shelves.compactMap { shelf -> Record? in
            let items = shelf.items.compactMap(Self.archivedItem)
            guard !items.isEmpty else { return nil }
            return Record(
                id: shelf.id, createdAt: shelf.createdAt, closedAt: shelf.closedAt, items: items,
                name: shelf.customName, color: shelf.color, pinned: shelf.isPinned ? true : nil
            )
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(records), data != lastSaved else { return false }

        let manager = FileManager.default
        let folder = fileURL.deletingLastPathComponent()
        do {
            try manager.createDirectory(
                at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
            try data.write(to: fileURL, options: .atomic)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            lastSaved = data
            return true
        } catch {
            NSLog("Posa: recent shelves not saved (%@)", error.localizedDescription)
            return false
        }
    }

    private static func archivedItem(_ item: ShelfItem) -> Item? {
        switch item.kind {
        case .file(let url, let isDirectory, let isManagedTemporary):
            guard !isManagedTemporary else { return nil }
            return Item(name: item.displayName, url: url, isDirectory: isDirectory, byteSize: item.byteSize)
        case .webURL(let url, _):
            return Item(name: item.displayName, url: url, isDirectory: false, byteSize: 0)
        case .text:
            return nil
        }
    }

    private static func shelfItem(_ item: Item) -> ShelfItem? {
        let kind: ShelfItem.Kind = item.url.isFileURL
            ? .file(url: item.url, isDirectory: item.isDirectory, isManagedTemporary: false)
            : .webURL(url: item.url, title: item.name)
        return ShelfItem(kind: kind, displayName: item.name, byteSize: item.byteSize)
    }
}
