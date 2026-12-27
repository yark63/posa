import AppIntents
import AppKit
import SwiftUI
import WidgetKit

@main
struct PosaWidgets: WidgetBundle {
    var body: some Widget {
        RecentShelvesWidget()
        if #available(macOS 26.0, *) {
            NewShelfControl()
            ClipboardControl()
        }
    }
}

// MARK: - Recent shelves

/// Drops one unreadable element instead of losing the whole list (matches `RecentShelvesArchive`).
private struct Lossy<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? decoder.singleValueContainer().decode(Value.self)
    }
}

/// The few fields of Posa's recent list that the widget shows. The list is only read, never written.
struct RecentShelf: Decodable, Identifiable {
    struct Item: Decodable { let name: String }

    private enum CodingKeys: String, CodingKey { case id, items, closedAt, name, pinned }

    let id: UUID
    let items: [Item]
    let closedAt: Date?
    let name: String?
    let pinned: Bool?

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        items = (try values.decode([Lossy<Item>].self, forKey: .items)).compactMap(\.value)
        closedAt = (try? values.decodeIfPresent(Date.self, forKey: .closedAt)) ?? nil
        name = (try? values.decodeIfPresent(String.self, forKey: .name)) ?? nil
        pinned = (try? values.decodeIfPresent(Bool.self, forKey: .pinned)) ?? nil
    }

    var title: String { name ?? (items.count == 1 ? items[0].name : "\(items.count) éléments") }

    static func decode(from data: Data) -> [RecentShelf] {
        guard let decoded = try? JSONDecoder().decode([Lossy<RecentShelf>].self, from: data) else { return [] }
        let latest = Array(decoded.compactMap(\.value).filter { !$0.items.isEmpty }.reversed())
        return latest.filter { $0.pinned == true } + latest.filter { $0.pinned != true }
    }

    static func load() -> [RecentShelf] {
        // Inside the sandbox, the usual folders point to the widget's own container
        guard let home = getpwuid(getuid())?.pointee.pw_dir else { return [] }
        let file = URL(fileURLWithPath: String(cString: home)).appending(path: "Library/Application Support/Posa/recent-shelves.json")
        guard let data = try? Data(contentsOf: file) else { return [] }
        return decode(from: data)
    }
}

struct RecentEntry: TimelineEntry {
    let date: Date
    let shelves: [RecentShelf]
}

struct RecentProvider: TimelineProvider {
    func placeholder(in context: Context) -> RecentEntry { RecentEntry(date: .now, shelves: []) }

    func getSnapshot(in context: Context, completion: @escaping (RecentEntry) -> Void) {
        completion(RecentEntry(date: .now, shelves: RecentShelf.load()))
    }

    /// Posa asks for a refresh when the list changes, so nothing is scheduled.
    func getTimeline(in context: Context, completion: @escaping (Timeline<RecentEntry>) -> Void) {
        completion(Timeline(entries: [RecentEntry(date: .now, shelves: RecentShelf.load())], policy: .never))
    }
}

struct RecentShelvesWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "dev.yark63.posa.recent", provider: RecentProvider()) { entry in
            RecentShelvesView(entry: entry).containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Étagères récentes")
        .description("Rouvre une étagère fermée en un clic.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct RecentShelvesView: View {
    let entry: RecentEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Étagères").font(.system(size: 12, weight: .semibold))
                Spacer()
                Link(destination: URL(string: "posa://new")!) { Image(systemName: "plus") }
                    .accessibilityLabel("Nouvelle étagère")
            }
            if entry.shelves.isEmpty {
                Spacer()
                Text("Aucune étagère récente").font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
            } else {
                ForEach(entry.shelves.prefix(4)) { shelf in
                    Link(destination: URL(string: "posa://recent/\(shelf.id.uuidString)")!) {
                        HStack(spacing: 6) {
                            Image(systemName: shelf.pinned == true ? "pin.fill" : "tray").foregroundStyle(.secondary)
                            Text(shelf.title).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 0)
                            if family == .systemMedium {
                                Text("\(shelf.items.count)").foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                        .font(.system(size: 11.5))
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }
}

// MARK: - Control Center

struct OpenNewShelfIntent: AppIntent {
    static let title: LocalizedStringResource = "Nouvelle étagère"
    static let isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult {
        NSWorkspace.shared.open(URL(string: "posa://new")!)
        return .result()
    }
}

struct OpenClipboardShelfIntent: AppIntent {
    static let title: LocalizedStringResource = "Presse-papiers vers l'étagère"
    static let isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult {
        NSWorkspace.shared.open(URL(string: "posa://clipboard")!)
        return .result()
    }
}

@available(macOS 26.0, *)
struct NewShelfControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "dev.yark63.posa.control.new") {
            ControlWidgetButton(action: OpenNewShelfIntent()) { Label("Nouvelle étagère", systemImage: "tray.2") }
        }
        .displayName("Nouvelle étagère")
    }
}

@available(macOS 26.0, *)
struct ClipboardControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "dev.yark63.posa.control.clipboard") {
            ControlWidgetButton(action: OpenClipboardShelfIntent()) { Label("Presse-papiers vers l'étagère", systemImage: "doc.on.clipboard") }
        }
        .displayName("Presse-papiers vers l'étagère")
    }
}
