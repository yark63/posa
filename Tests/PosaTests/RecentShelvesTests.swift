import Foundation
import Testing
@testable import PosaCore

@MainActor
@Suite("Recent shelves")
struct RecentShelvesTests {
    private func file(_ name: String) -> ShelfItem {
        ShelfItem(
            kind: .file(url: URL(fileURLWithPath: "/tmp/posa-tests/\(name)"), isDirectory: false, isManagedTemporary: false),
            displayName: name,
            byteSize: 10
        )
    }

    private func makeArchive() -> (RecentShelvesArchive, URL) {
        let url = FileManager.default.temporaryDirectory.appending(path: "posa-tests-\(UUID().uuidString)/recent.json")
        return (RecentShelvesArchive(fileURL: url), url)
    }

    @Test("Lists closed shelves newest first and reopens the chosen one")
    func reopensChosenShelf() throws {
        let store = ShelfStore()
        let old = store.createShelf(items: [file("a"), file("b"), file("c")], presentation: .notch)
        let new = store.createShelf(items: [file("d")])
        store.closeShelf(old.id)
        store.closeShelf(new.id)
        #expect(store.recentShelves.map(\.id) == [new.id, old.id])
        #expect(store.recentShelves.map(\.summaryTitle) == ["d", "a et 2 autres"])

        let reopened = try #require(store.reopenRecentShelf(old.id, isAvailable: { $0.displayName != "b" }))
        #expect(reopened.items.map(\.displayName) == ["a", "c"])
        #expect(reopened.presentation == .floating)
        #expect(store.recentShelves.map(\.id) == [new.id])
        #expect(store.shelves.map(\.id) == [old.id])
    }

    @Test("A shelf whose files are unreachable stays in the list")
    func keepsUnavailableShelf() {
        let store = ShelfStore()
        let shelf = store.createShelf(items: [file("a")])
        store.closeShelf(shelf.id)
        #expect(store.reopenRecentShelf(shelf.id, isAvailable: { _ in false }) == nil)
        #expect(store.recentShelves.count == 1)
    }

    @Test("Clearing the list forgets shelves only, and cleans Posa's own temporary files")
    func clears() {
        var deleted: [URL] = []
        let store = ShelfStore(tempCleanupHandler: { deleted.append($0) })
        let temp = URL(fileURLWithPath: "/tmp/posa-tests/capture.png")
        let capture = ShelfItem(kind: .file(url: temp, isDirectory: false, isManagedTemporary: true), displayName: "capture", byteSize: 1)
        let closed = store.createShelf(items: [file("a"), capture])
        let open = store.createShelf(items: [file("b"), file("c")])
        let removed = open.items[0].id
        store.closeShelf(closed.id)
        store.removeItem(removed, from: open.id)

        store.clearRecentShelves()
        #expect(store.recentShelves.isEmpty)
        #expect(store.canUndo) // the removed item can still be restored
        #expect(deleted == [temp])
    }

    @Test("Closed and open shelves survive a relaunch, private snippets and temporary files do not")
    func survivesRelaunch() throws {
        let (archive, url) = makeArchive()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let store = ShelfStore()
        let link = ShelfItem.fromWebURL(try #require(URL(string: "https://apple.com")), title: "Apple")
        let secret = ShelfItem(kind: .text(content: "motdepasse", tempFileURL: nil), displayName: "motdepasse", byteSize: 10)
        let temp = ShelfItem(
            kind: .file(url: URL(fileURLWithPath: "/tmp/capture.png"), isDirectory: false, isManagedTemporary: true),
            displayName: "capture", byteSize: 1
        )
        let closed = store.createShelf(items: [file("a"), link, secret, temp])
        store.closeShelf(closed.id)
        let open = store.createShelf(items: [file("b")])
        _ = store.createShelf(items: [secret])
        archive.save(store.shelvesToArchive)

        let raw = try String(contentsOf: url, encoding: .utf8)
        #expect(!raw.contains("motdepasse") && !raw.contains("capture"))
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)

        let next = ShelfStore()
        next.restoreRecentShelves(archive.load())
        #expect(next.recentShelves.map(\.id) == [open.id, closed.id])
        #expect(next.recentShelves[1].items.map(\.displayName) == ["a", "Apple"])
        #expect(next.shelves.isEmpty)
    }

    @Test("A damaged file is ignored")
    func ignoresDamagedFile() throws {
        let (archive, url) = makeArchive()
        #expect(archive.load().isEmpty)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try Data("{oups".utf8).write(to: url)
        #expect(archive.load().isEmpty)
    }
}
