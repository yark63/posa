import AppKit
import Foundation
import Testing
@testable import PosaCore

/// Defects found by a full review of the code before 0.4.1.
@MainActor
@Suite("Audit fixes", .serialized)
struct AuditFixesTests {
    private func file(_ path: String, temporary: Bool = false) -> ShelfItem {
        let url = URL(filePath: path)
        return ShelfItem(kind: .file(url: url, isDirectory: false, isManagedTemporary: temporary), displayName: url.lastPathComponent, byteSize: 1)
    }
    private let link = ShelfItem(kind: .webURL(url: URL(string: "https://example.com")!, title: nil), displayName: "Lien", byteSize: 0)
    private var posaFolder: String { PasteboardIngester.defaultTempDirectory().path }

    @Test func notchRefusesItsOwnFilesButTakesOthers() throws {
        _ = NSApplication.shared
        let screen = try #require(NSScreen.screens.first)
        let panel = NotchShelfPanel(screen: screen), other = NotchShelfPanel(screen: screen)
        let view = try #require(panel.contentView), twin = try #require(other.contentView)
        #expect(view.draggingEntered(FakeDrag(source: view)) == [])
        #expect(view.draggingEntered(FakeDrag(source: twin)) == []) // same shelf, other screen
        #expect(view.draggingEntered(FakeDrag(source: nil)) == .copy)
        #expect(view.draggingEntered(FakeDrag(source: NSView())) == .copy) // another shelf
        view.draggingEnded(FakeDrag(source: nil))
    }

    @Test func undoNeverReopensASecondNotchShelf() throws {
        let store = ShelfStore()
        let first = store.createShelf(items: [file("/tmp/a")], presentation: .notch)
        store.closeShelf(first.id)
        let second = store.createShelf(items: [file("/tmp/b")], presentation: .notch)
        _ = store.undo()
        #expect(store.shelf(id: first.id)?.presentation == .floating)
        #expect(store.notchShelf()?.id == second.id)
    }

    @Test func previewSkipsWebLinksInTheCount() {
        let items = [link, file("/tmp/a"), link, file("/tmp/b")]
        #expect((0..<4).map { QuickLookCoordinator.previewIndex(of: $0, in: items) } == [0, 0, 1, 1])
        #expect(QuickLookCoordinator.previewIndex(of: 1, in: [file("/tmp/a"), link]) == 0)
    }

    @Test func oneUnreadableValueDoesNotEmptyTheRecentList() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "posa-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "recent.json")
        let store = ShelfStore()
        let colored = store.createShelf(items: [file("/tmp/a"), file("/tmp/b")]), plain = store.createShelf(items: [file("/tmp/c")])
        let broken = store.createShelf(items: [file("/tmp/d")])
        store.setColor(.blue, for: colored.id)
        store.setPinned(true, for: colored.id)
        let archive = RecentShelvesArchive(fileURL: url)
        archive.save(store.shelvesToArchive)
        #expect(archive.load().count == 3)
        #expect(!FileManager.default.fileExists(atPath: archive.damagedCopyURL.path)) // healthy file: no copy

        var records = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
        for index in records.indices {
            switch records[index]["id"] as? String {
            case colored.id.uuidString:
                records[index]["color"] = "turquoise-2030"
                var items = try #require(records[index]["items"] as? [[String: Any]])
                items[1]["byteSize"] = "gros"
                records[index]["items"] = items
            case broken.id.uuidString: records[index]["id"] = 12
            default: break
            }
        }
        let damaged = try JSONSerialization.data(withJSONObject: records)
        try damaged.write(to: url)

        let shelves = RecentShelvesArchive(fileURL: url).load()
        #expect(Set(shelves.map(\.id)) == [colored.id, plain.id])
        let kept = try #require(shelves.first { $0.id == colored.id })
        #expect(kept.isPinned && kept.color == nil && kept.items.map(\.displayName) == ["a"])
        #expect(try Data(contentsOf: archive.damagedCopyURL) == damaged)
        let mode = try FileManager.default.attributesOfItem(atPath: archive.damagedCopyURL.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        archive.forgetDamagedCopy()
        #expect(!FileManager.default.fileExists(atPath: archive.damagedCopyURL.path))
    }

    @Test func oneUnreadableSettingDoesNotEmptyItsList() throws {
        let defaults = makeTestDefaults()
        let preferences = PreferencesStore(defaults: defaults)
        preferences.customActions = [CustomAction(name: "Un", action: .zip), CustomAction(name: "Deux", action: .makePDF)]
        let key = "posa.actions.custom"
        let data = try #require(defaults.data(forKey: key))
        var saved = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        saved[0]["action"] = ["inconnue": [String: String]()]
        defaults.set(try JSONSerialization.data(withJSONObject: saved), forKey: key)
        #expect(preferences.customActions.map(\.name) == ["Deux"])
        // Nothing readable: the default, not an empty choice
        defaults.set(Data(#"["x"]"#.utf8), forKey: "posa.actions.instant")
        #expect(preferences.instantActions == PreferencesStore.defaultInstantActions)
        preferences.instantActions = []
        #expect(preferences.instantActions.isEmpty)
    }

    @Test func renamedResultStaysTemporaryUntilFiledElsewhere() {
        var deleted: [URL] = []
        let store = ShelfStore(tempCleanupHandler: { deleted.append($0) })
        let result = file("\(posaFolder)/Actions/1/a.zip", temporary: true), original = file("/tmp/posa-tests/b.txt")
        let shelf = store.createShelf(items: [result, original])
        let renamed = URL(filePath: "/private\(posaFolder)/Actions/1/Devis.zip")
        store.relocate([result.fileURL!: renamed, original.fileURL!: URL(filePath: "/tmp/posa-tests/c.txt")])
        #expect(store.shelf(id: shelf.id)?.items.map { $0.managedTemporaryURL != nil } == [true, false])
        store.relocate([renamed: URL(filePath: "/tmp/posa-tests/Devis.zip")])
        store.cleanupAllManagedTemporaryFiles()
        #expect(deleted.isEmpty && store.unsavedTemporaryItems.isEmpty)
        #expect(!PasteboardIngester.isInside(URL(filePath: "/tmp/Posa"), URL(filePath: "/tmp/Posa-2/a")))
    }

    @Test func quittingAsksOnlyForWhatWouldBeLost() {
        let store = ShelfStore()
        let zip = file("\(posaFolder)/a.zip", temporary: true), pdf = file("\(posaFolder)/b.pdf", temporary: true)
        let shelf = store.createShelf(items: [zip, pdf, file("/tmp/photo.jpg"), link])
        let second = store.createShelf(items: [zip])
        #expect(store.unsavedTemporaryItems.map(\.displayName) == ["a.zip", "b.pdf"]) // on two shelves, counted once
        store.closeShelf(second.id)
        _ = store.markTakenOut([zip.id], from: shelf.id)
        #expect(store.unsavedTemporaryItems.map(\.displayName) == ["b.pdf"])
        store.closeShelf(shelf.id)
        #expect(store.unsavedTemporaryItems.isEmpty)
    }

    @Test func resultGivenToAnotherShelfStaysTemporary() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.writeObjects([URL(filePath: "\(posaFolder)/Actions/1/a.zip") as NSURL, URL(filePath: "/tmp/b.txt") as NSURL])
        #expect(PasteboardIngester.extractItems(from: board).map { $0.managedTemporaryURL != nil } == [true, false])
    }
}

private final class FakeDrag: NSObject, NSDraggingInfo {
    let draggingSource: Any?
    @MainActor init(source: Any?) {
        draggingSource = source
        super.init()
    }
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { NSPasteboard(name: .drag) }
    var draggingSequenceNumber: Int { 0 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 0
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    func enumerateDraggingItems(
        options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
    func resetSpringLoading() {}
}
