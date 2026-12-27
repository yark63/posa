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

    /// The same record read piece by piece: an unknown color costs the color, not the shelf.
    private struct ReadableRecord: Decodable {
        let record: Record
        let isComplete: Bool

        private enum CodingKeys: String, CodingKey { case id, createdAt, closedAt, items, name, color, pinned }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            var complete = true
            func optional<T: Decodable>(_ type: T.Type, _ key: CodingKeys) -> T? {
                do { return try values.decodeIfPresent(type, forKey: key) } catch {
                    complete = false
                    return nil
                }
            }
            let items = try values.decode([Lossy<Item>].self, forKey: .items)
            record = Record(
                id: try values.decode(UUID.self, forKey: .id),
                createdAt: optional(Date.self, .createdAt) ?? Date(), closedAt: optional(Date.self, .closedAt),
                items: items.compactMap(\.value), name: optional(String.self, .name),
                color: optional(ShelfColor.self, .color), pinned: optional(Bool.self, .pinned)
            )
            isComplete = complete && items.allSatisfy { $0.value != nil }
        }
    }

    private struct Item: Codable {
        let name: String
        let url: URL
        let isDirectory: Bool
        let byteSize: Int64
        // Absent from files written by older versions
        var sizeIsPartial: Bool?
    }

    private let fileURL: URL
    private var lastSaved: Data?

    public init(fileURL: URL = RecentShelvesArchive.defaultURL) {
        self.fileURL = fileURL
    }

    public nonisolated static var defaultURL: URL {
        URL.applicationSupportDirectory.appending(path: "Posa/recent-shelves.json")
    }

    /// The file as it was when a part of it could not be read, since the next save replaces it.
    var damagedCopyURL: URL { fileURL.deletingLastPathComponent().appending(path: "recent-shelves-illisible.json") }

    public func forgetDamagedCopy() { try? FileManager.default.removeItem(at: damagedCopyURL) }

    private func keepDamagedCopy(_ data: Data) {
        do {
            try data.write(to: damagedCopyURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: damagedCopyURL.path)
        } catch {
            NSLog("Posa: damaged recent shelves not copied (%@)", error.localizedDescription)
        }
    }

    /// Oldest first. A missing file means no recent shelves; in a damaged one, everything readable is kept.
    public func load() -> [Shelf] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let read = (try? JSONDecoder().decode([Lossy<ReadableRecord>].self, from: data)) ?? nil
        if read?.allSatisfy({ $0.value?.isComplete == true }) != true { keepDamagedCopy(data) }
        return (read ?? []).compactMap(\.value?.record).compactMap { record in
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
            return Item(
                name: item.displayName, url: url, isDirectory: isDirectory, byteSize: item.byteSize,
                sizeIsPartial: item.sizeIsPartial ? true : nil
            )
        case .webURL(let url, _):
            return Item(name: item.displayName, url: url, isDirectory: false, byteSize: 0)
        case .text:
            return nil
        }
    }

    private static func shelfItem(_ item: Item) -> ShelfItem? {
        guard item.url.isFileURL || ShelfItem.isWebLink(item.url) else { return nil }
        let kind: ShelfItem.Kind = item.url.isFileURL
            ? .file(url: item.url, isDirectory: item.isDirectory, isManagedTemporary: false)
            : .webURL(url: item.url, title: item.name)
        return ShelfItem(kind: kind, displayName: item.name, byteSize: item.byteSize, sizeIsPartial: item.sizeIsPartial ?? false)
    }
}
