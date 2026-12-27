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

    @Test func folderWatcherCleansUpOnDeinitWithoutStop() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "posa-watcher-deinit-\(UUID().uuidString)")
        let sub = folder.appending(path: "sub")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        var fired = false
        weak var weakStreamWatcher: FolderWatcher?
        weak var weakFlatWatcher: FolderWatcher?
        do {
            let streamWatcher = try #require(FolderWatcher(folder: folder, includesSubfolders: true, settleDelay: .milliseconds(30)) { _ in
                fired = true
            })
            let flatWatcher = try #require(FolderWatcher(folder: folder, includesSubfolders: false, settleDelay: .milliseconds(30)) { _ in
                fired = true
            })
            weakStreamWatcher = streamWatcher
            weakFlatWatcher = flatWatcher
        }
        #expect(weakStreamWatcher == nil && weakFlatWatcher == nil)

        try Data("x".utf8).write(to: sub.appending(path: "late.txt"))
        try Data("y".utf8).write(to: folder.appending(path: "late2.txt"))
        try await Task.sleep(for: .milliseconds(450))
        #expect(!fired)
    }

    @Test func hotKeyManagerUnregistersOnDeinitWithoutExplicitCall() {
        let combo = KeyCombo(keyCode: 111, modifiers: 0x100 | 0x200 | 0x800) // F12 + Cmd+Shift+Opt
        weak var weakManager: GlobalHotKeyManager?
        do {
            let manager = GlobalHotKeyManager()
            manager.register([.newFloatingShelf: combo])
            weakManager = manager
        }
        #expect(weakManager == nil)
        let second = GlobalHotKeyManager()
        second.register([.newFloatingShelf: combo])
        second.unregisterAll()
    }

    @Test func glassPopoverPanelDismissesOnceAndCleansUpOnDeinit() {
        _ = NSApplication.shared
        var dismissed = 0
        autoreleasepool {
            let panel = GlassPopoverPanel(
                contentRect: NSRect(x: 0, y: 0, width: 200, height: 120),
                level: .floating,
                onDismiss: { dismissed += 1 }
            )
            panel.installDismissMonitors()
            #expect(panel.hasActiveMonitors)
            panel.dismiss()
            #expect(!panel.hasActiveMonitors)
            panel.dismiss()
            panel.close()
        }
        #expect(dismissed == 1)
    }

    @Test func closedPocketBuildsDetailTilesLazilyAndReleasesThemOnCollapse() {
        _ = NSApplication.shared
        let items = (0..<120).map {
            ShelfItem(kind: .webURL(url: URL(string: "https://example.com/\($0)")!, title: nil), displayName: "Lien \($0)", byteSize: 0)
        }
        let shelf = Shelf(items: items)
        let card = FrostedSquareCardView(shelf: shelf)
        card.update(with: shelf, isDetailExpanded: false, selectedIndex: 0)
        #expect(card.builtTileCount == 0)

        card.prepareForDetailTransition(with: shelf, isDetailExpanded: true, selectedIndex: 0)
        #expect(card.builtTileCount == 120)

        card.finalizeDetailVisibility(isDetailExpanded: false)
        #expect(card.builtTileCount == 0)
    }

    @Test func detailTileHoverFocusAllowsOnlyOneHoveredTileAtATime() {
        _ = NSApplication.shared
        let a = ShelfItem(kind: .webURL(url: URL(string: "https://example.com/a")!, title: nil), displayName: "A", byteSize: 0)
        let b = ShelfItem(kind: .webURL(url: URL(string: "https://example.com/b")!, title: nil), displayName: "B", byteSize: 0)
        let tileA = ShelfDetailTileView(frame: NSRect(x: 0, y: 0, width: 64, height: 64), item: a, isSelected: false, isList: false, scale: 2)
        let tileB = ShelfDetailTileView(frame: NSRect(x: 70, y: 0, width: 64, height: 64), item: b, isSelected: false, isList: false, scale: 2)

        tileA.mouseEntered(with: NSEvent())
        #expect(tileA.isHovered && !tileB.isHovered)
        tileB.mouseEntered(with: NSEvent())
        #expect(!tileA.isHovered && tileB.isHovered)
        HoverFocus.recheck()
        #expect(!tileA.isHovered && !tileB.isHovered)
    }

    @Test func folderWatcherReportsFilesArrivingDuringTheFirstScan() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "posa-watcher-start-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("ancien".utf8).write(to: folder.appending(path: "ancien.txt"))
        try await Task.sleep(for: .milliseconds(50))

        var reported: [String] = []
        let watcher = try #require(FolderWatcher(folder: folder, includesSubfolders: true, settleDelay: .milliseconds(40)) { urls in
            reported += urls.map(\.lastPathComponent)
        })
        defer { watcher.stop() }
        // Written before the main actor is released, so before the first scan is remembered
        try Data("neuf".utf8).write(to: folder.appending(path: "neuf.txt"))
        for _ in 0..<60 where reported.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        #expect(reported == ["neuf.txt"])
    }

    @Test func folderWatcherDoesNotReportPreExistingFilesBeyondCapWhenEarlierFileDeleted() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "posa-watcher-cap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        // Create 8 pre-existing files backdated in the past so they precede watcher start
        let past = Date().addingTimeInterval(-3600)
        var existing: [URL] = []
        for idx in 0..<8 {
            let file = folder.appending(path: "old-\(idx).txt")
            try Data("old-\(idx)".utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: past, .creationDate: past], ofItemAtPath: file.path)
            existing.append(file)
        }

        // Wait a tiny beat so watcher.startedAt is strictly newer than the pre-existing files' addedToDirectoryDate
        try await Task.sleep(for: .milliseconds(50))

        var reported: [String] = []
        let watcher = try #require(FolderWatcher(
            folder: folder,
            includesSubfolders: false,
            settleDelay: .milliseconds(40),
            maxEntries: 5
        ) { urls in
            reported += urls.map(\.lastPathComponent)
        })
        defer { watcher.stop() }

        // Deleting an earlier file shifts old files #6..#8 into the cap window: none of them should be reported
        try FileManager.default.removeItem(at: existing[0])
        try await Task.sleep(for: .milliseconds(250))
        #expect(reported.isEmpty)
    }

    @Test func pasteboardIngesterExtractsAllRawImagesWhenMultipleAreCopied() throws {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        pb.clearContents()

        func tinyPNG() throws -> Data {
            let rep = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0
            ))
            return try #require(rep.representation(using: .png, properties: [:]))
        }

        let item1 = NSPasteboardItem()
        item1.setData(try tinyPNG(), forType: .png)
        let item2 = NSPasteboardItem()
        item2.setData(try tinyPNG(), forType: .png)
        #expect(pb.writeObjects([item1, item2]))

        let tempDir = FileManager.default.temporaryDirectory.appending(path: "posa-multi-img-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let extracted = PasteboardIngester.extractItems(from: pb, tempDirectory: tempDir)
        #expect(extracted.count == 2)
        for item in extracted {
            #expect(item.managedTemporaryURL != nil)
        }
    }

    @Test func watchedFolderCapsSeparateShelvesAtFivePerBurst() {
        let makeItems: (Int) -> [ShelfItem] = { count in
            (0..<count).map {
                ShelfItem.fromFileURL(URL(filePath: "/tmp/posa-burst-\($0).txt"))
            }
        }
        #expect(AppDelegate.watchedFolderBatches(for: makeItems(3), separateShelves: true).count == 3)
        #expect(AppDelegate.watchedFolderBatches(for: makeItems(5), separateShelves: true).count == 5)
        let burst = AppDelegate.watchedFolderBatches(for: makeItems(20), separateShelves: true)
        #expect(burst.count == 1)
        #expect(burst[0].count == 20)
    }

    @Test func settingsResultsFolderMenuOffersDirectChangeWhenAlreadySet() {
        _ = NSApplication.shared
        let prefs = PreferencesStore(defaults: makeTestDefaults())
        prefs.resultsFolder = URL(filePath: "/tmp/MesResultats")
        let controller = PreferencesWindowController(preferences: prefs, onRecordingShortcut: { _ in }, onClose: {})
        controller.select(.actions)
        func popups(in view: NSView) -> [NSPopUpButton] {
            var found: [NSPopUpButton] = []
            if let popup = view as? NSPopUpButton { found.append(popup) }
            for sub in view.subviews { found += popups(in: sub) }
            return found
        }
        let allPopups = popups(in: controller.window!.contentView!)
        let resultsPopup = allPopups.first { $0.itemTitles.contains("Tant que Posa est ouvert") }
        #expect(resultsPopup != nil)
        #expect(resultsPopup?.itemTitles.contains("Dans « MesResultats »") == true)
        #expect(resultsPopup?.itemTitles.contains("Autre dossier…") == true)
        controller.close()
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
