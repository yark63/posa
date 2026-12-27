import Foundation
import Testing
@testable import PosaCore

@MainActor
@Suite("Shelf settings and automation")
struct ShelfSettingsTests {
    private func file(_ name: String, size: Int64 = 1, temporary: Bool = false) -> ShelfItem {
        ShelfItem(
            kind: .file(url: URL(fileURLWithPath: "/tmp/posa-tests/\(name)"), isDirectory: false, isManagedTemporary: temporary),
            displayName: name, byteSize: size
        )
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("posa-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test("Files are copied by default, and settings survive a relaunch")
    func preferences() throws {
        let defaults = makeTestDefaults()
        let store = PreferencesStore(defaults: defaults)
        #expect(!store.movesOnDragOut && store.dragModifier == .off && store.watchedFolders.isEmpty)

        store.movesOnDragOut = true
        store.customActions = [CustomAction(name: "Pour le web", action: .resize(maxSide: 2000))]
        store.instantActions = [.zip, .mail, .airDrop, .makePDF, .messages]
        store.watchedFolders = [WatchedFolder(url: URL(fileURLWithPath: "/tmp/é t é"))]
        let again = PreferencesStore(defaults: defaults)
        #expect(again.movesOnDragOut)
        #expect(again.customActions.map(\.action) == [.resize(maxSide: 2000)])
        #expect(again.instantActions.count == PreferencesStore.maxInstantActions)
        #expect(again.watchedFolders.map(\.url.path) == ["/tmp/é t é"])
    }

    @Test("A shelf closes by itself once all its files are out, together or one by one")
    func closesWhenEverythingIsOut() throws {
        #expect(PreferencesStore(defaults: makeTestDefaults()).closeAfterDragOut == .always)
        let store = ShelfStore()
        let items = ["a", "b", "c"].map { ShelfItem.fromFileURL(URL(filePath: "/tmp/\($0).txt")) }
        let shelf = store.createShelf(presentation: .floating)
        store.addItems(items, to: shelf.id)
        #expect(!store.markTakenOut([items[0].id], from: shelf.id))
        #expect(!store.markTakenOut([items[0].id, items[1].id], from: shelf.id))
        #expect(store.markTakenOut([items[2].id], from: shelf.id))
        // A new file is not out yet
        store.addItems([.fromFileURL(URL(filePath: "/tmp/d.txt"))], to: shelf.id)
        #expect(!store.markTakenOut([items[0].id], from: shelf.id))
    }

    @Test("Keeps the chosen order when files are added")
    func sorts() {
        let store = ShelfStore()
        let shelf = store.createShelf(items: [file("photo 10", size: 5), file("photo 2", size: 9)])
        store.sort(shelf.id, by: .nameAscending)
        store.addItems([file("photo 3", size: 1)], to: shelf.id)
        #expect(store.shelves[0].items.map(\.displayName) == ["photo 2", "photo 3", "photo 10"])
        store.sort(shelf.id, by: .size)
        #expect(store.shelves[0].items.map(\.byteSize) == [9, 5, 1])
    }

    @Test("Pinned shelves survive clearing, eviction and a relaunch")
    func pins() throws {
        let store = ShelfStore(maxUndoDepth: 2)
        let pinned = store.createShelf(items: [file("contrat")])
        store.setPinned(true, for: pinned.id)
        store.rename(pinned.id, to: "  Client  ")
        store.setColor(.blue, for: pinned.id)
        store.closeShelf(pinned.id)
        for index in 0..<4 { store.closeShelf(store.createShelf(items: [file("f\(index)")]).id) }
        #expect(store.recentShelves.map(\.summaryTitle) == ["f3", "f2", "Client"])

        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = RecentShelvesArchive(fileURL: folder.appendingPathComponent("recent.json"))
        archive.save(store.shelvesToArchive)
        let next = ShelfStore(maxUndoDepth: 1)
        next.restoreRecentShelves(archive.load())
        #expect(next.recentShelves.map(\.summaryTitle) == ["f3", "Client"])
        next.clearRecentShelves()
        #expect(next.recentShelves.first?.isPinned == true && next.recentShelves.first?.color == .blue)
        next.forgetRecentShelf(pinned.id)
        #expect(next.recentShelves.isEmpty)
    }

    @Test("Clearing a shelf keeps it open and can be undone")
    func clears() {
        let store = ShelfStore()
        let shelf = store.createShelf(items: [file("a")])
        store.clearShelf(shelf.id)
        #expect(store.shelves.map(\.isEmpty) == [true])
        _ = store.undo()
        #expect(store.shelves.count == 2 && store.shelves[1].items.count == 1)
    }

    @Test("Shelves follow moved files, and a filed result is never cleaned up by Posa")
    func followsMoves() {
        var deleted: [URL] = []
        let store = ShelfStore(tempCleanupHandler: { deleted.append($0) })
        let result = file("Archive.zip", temporary: true)
        let open = store.createShelf(items: [result, file("b")])
        let recent = store.createShelf(items: [result])
        store.closeShelf(recent.id)

        let target = URL(fileURLWithPath: "/tmp/posa-tests/Rangé/Archive.zip")
        store.relocate([result.fileURL!: target])
        #expect(store.shelf(id: open.id)?.items[0].fileURL == target)
        #expect(store.recentShelves[0].items[0].fileURL == target)
        store.cleanupAllManagedTemporaryFiles()
        #expect(deleted.isEmpty)
    }

    @Test("A watched folder reports finished new files only")
    func watchesFolder() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = folder.appendingPathComponent("ancien.txt")
        try Data("x".utf8).write(to: old)

        var seen: [String] = []
        let watcher = try #require(FolderWatcher(folder: folder, settleDelay: .milliseconds(60)) { seen += $0.map(\.lastPathComponent) })
        defer { watcher.stop() }
        try FileManager.default.moveItem(at: old, to: folder.appendingPathComponent("renommé.txt"))
        let partial = folder.appendingPathComponent("film.mp4.crdownload")
        try Data("12".utf8).write(to: partial)
        try Data("n".utf8).write(to: folder.appendingPathComponent("nouveau.txt"))
        // A busy Mac may need longer than usual; the extra moment would reveal a file reported by mistake
        func settle(_ count: Int) async throws {
            for _ in 0..<100 where seen.count < count { try await Task.sleep(for: .milliseconds(50)) }
            try await Task.sleep(for: .milliseconds(200))
        }
        try await settle(1)
        #expect(seen == ["nouveau.txt"])

        try FileManager.default.moveItem(at: partial, to: folder.appendingPathComponent("film.mp4"))
        try await settle(2)
        #expect(seen == ["nouveau.txt", "film.mp4"])
        #expect(FolderWatcher(folder: folder.appendingPathComponent("absent"), onNewFiles: { _ in }) == nil)
    }

    @Test("Scripts get the paths as they are, and only executable files are listed")
    func runsScripts() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appendingPathComponent("sortie.txt")
        let script = folder.appendingPathComponent("Lister"), notes = folder.appendingPathComponent("notes.txt")
        try "#!/bin/sh\nfor f in \"$@\"; do echo \"$f\" >> '\(output.path)'; done\n".write(to: script, atomically: true, encoding: .utf8)
        try "x".write(to: notes, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)

        let listed = ScriptLibrary(folder: folder).scripts()
        #expect(listed.map(\.lastPathComponent) == ["Lister"])
        let tricky = URL(fileURLWithPath: "/tmp/a b; $(touch pirate) 'c'.txt")
        try await ScriptLibrary.run(script, on: [tricky])
        #expect(try String(contentsOf: output, encoding: .utf8) == tricky.path + "\n")

        try "#!/bin/sh\nexit 3\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        await #expect(throws: ScriptLibrary.ScriptError(name: "Lister", code: 3)) { try await ScriptLibrary.run(script, on: []) }
    }
}
