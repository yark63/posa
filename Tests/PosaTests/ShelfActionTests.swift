import AppKit
import Foundation
import Testing
@testable import PosaCore

@Suite("Shelf actions and placement", .serialized)
@MainActor
struct ShelfActionTests {
    private let folder: URL
    private let store = ShelfStore()
    private let preferences: PreferencesStore
    private let actions: ShelfActionController

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("posa-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        preferences = PreferencesStore(defaults: makeTestDefaults())
        actions = ShelfActionController(store: store, preferences: preferences)
    }

    private func file(_ name: String) throws -> ShelfItem {
        let url = folder.appendingPathComponent(name)
        try "contenu".write(to: url, atomically: true, encoding: .utf8)
        return .fromFileURL(url)
    }

    private func wait(for condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(25)) }
        #expect(condition())
    }

    private func titles(_ menu: NSMenu?) -> [String] { menu?.items.map(\.title) ?? [] }

    @Test func movingIsAnUntickedMenuOption() throws {
        let shelf = store.createShelf(items: [try file("a.txt")])
        func option() -> NSMenuItem? {
            actions.menu(for: shelf.id, items: shelf.items)?.items.first { $0.title == "Déplacer au lieu de copier en sortant" }
        }
        #expect(option()?.state == .off)
        #expect(!preferences.movesOnDragOut)
        preferences.movesOnDragOut = true
        #expect(option()?.state == .on)
    }

    @Test func menuOffersOnlyWhatFits() throws {
        let empty = store.createShelf()
        let emptyTitles = titles(actions.menu(for: empty.id, items: []))
        #expect(emptyTitles.contains("Ajouter du presse-papiers"))
        #expect(!emptyTitles.contains("AirDrop") && !emptyTitles.contains("Mettre à la corbeille…"))

        let text = store.createShelf(items: [try file("a.txt")])
        let textTitles = titles(actions.menu(for: text.id, items: text.items))
        #expect(textTitles.contains("Créer un ZIP") && textTitles.contains("Copier le contenu du texte"))
        #expect(!textTitles.contains("Images"))
    }

    @Test func zipArrivesAsATemporaryResultAndKeepsTheOriginal() async throws {
        let item = try file("a.txt")
        let shelf = store.createShelf(items: [item])
        var results: [ShelfItem] = []
        var replaced: Set<URL>?
        actions.onResults = { items, id, replaces in
            #expect(id == shelf.id)
            results = items
            replaced = replaces
        }
        actions.perform(.zip, on: [item], shelfID: shelf.id, replacesContent: true)
        try await wait { !results.isEmpty }
        #expect(replaced == [item.fileURL!])
        #expect(results.first?.managedTemporaryURL?.pathExtension == "zip")
        #expect(FileManager.default.fileExists(atPath: item.fileURL!.path))
        if let zip = results.first?.fileURL { try? FileManager.default.removeItem(at: zip.deletingLastPathComponent()) }
    }

    @Test func shelfFollowsMovedFiles() async throws {
        let item = try file("a.txt")
        let target = folder.appendingPathComponent("cible", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let shelf = store.createShelf(items: [item])
        actions.perform(.moveTo(folder: target), on: [item], shelfID: shelf.id)
        let moved = target.appendingPathComponent("a.txt").standardizedFileURL.path
        try await wait { store.shelf(id: shelf.id)?.items.first?.fileURL?.standardizedFileURL.path == moved }
        #expect(FileManager.default.fileExists(atPath: moved))
        #expect(!FileManager.default.fileExists(atPath: item.fileURL!.path))
    }

    @Test func selectionCanLeaveForItsOwnShelf() throws {
        let items = [try file("a.txt"), try file("b.txt")]
        let shelf = store.createShelf(items: items)
        #expect(!titles(actions.menu(for: shelf.id, items: items)).contains("Retirer de l'étagère"))
        let part = titles(actions.menu(for: shelf.id, items: [items[0]]))
        #expect(part.contains("Retirer de l'étagère") && part.contains("Mettre dans une nouvelle étagère"))
    }

    @Test func recentActionsComeFirstAndStayShort() throws {
        for action: FileAction in [.zip, .makePDF, .airDrop, .mail, .zip] { preferences.remember(action) }
        #expect(preferences.recentActions == [.zip, .mail, .airDrop])
        let shelf = store.createShelf(items: [try file("a.txt")])
        #expect(titles(actions.menu(for: shelf.id, items: shelf.items)).prefix(2) == ["Récentes", "Créer un ZIP"])
    }

    @Test func promisedFilesArriveTogetherOrTimeOut() async throws {
        var received: [[URL]] = []
        let url = folder.appendingPathComponent("photo.heic")
        let complete = PromiseGathering(expected: 2) { received.append($0) }
        complete.add(url)
        #expect(received.isEmpty)
        complete.add(nil)
        complete.add(url)
        #expect(received == [[url]])

        let late = PromiseGathering(expected: 2, patience: .milliseconds(50)) { received.append($0) }
        late.add(url)
        try await wait { received.count == 2 }
        #expect(received.last == [url])
    }

    @Test func watchRulesFilterFilesAndOldSettingsStillLoad() throws {
        var rules = WatchedFolder(url: folder)
        #expect(rules.accepts(name: "x.zip", bytes: 0))
        rules.extensions = WatchedFolder.parseExtensions("PDF, .jpg;*.png")
        #expect(rules.extensions == ["pdf", "jpg", "png"])
        rules.nameContains = "facture"
        rules.minimumMegabytes = 1
        #expect(rules.accepts(name: "Facture mai.PDF", bytes: 2_000_000))
        #expect(!rules.accepts(name: "Facture mai.PDF", bytes: 10) && !rules.accepts(name: "photo.jpg", bytes: 2_000_000))

        let defaults = makeTestDefaults()
        defaults.set(try JSONEncoder().encode([folder]), forKey: "posa.watch.folders")
        let old = PreferencesStore(defaults: defaults)
        #expect(old.watchedFolders.map(\.url.path) == [folder.path])
        old.movesOnDragOut = true
        old.resetSettings()
        #expect(!old.movesOnDragOut && old.watchedFolders.count == 1)
    }

    @Test func subfoldersAreWatchedOnRequest() async throws {
        let sub = folder.appendingPathComponent("sous/dossier", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try "ancien".write(to: sub.appendingPathComponent("ancien.txt"), atomically: true, encoding: .utf8)
        var seen: [String] = []
        let watcher = try #require(FolderWatcher(folder: folder, includesSubfolders: true, settleDelay: .milliseconds(60)) {
            seen += $0.map(\.lastPathComponent)
        })
        defer { watcher.stop() }
        try await Task.sleep(for: .milliseconds(300))
        try "neuf".write(to: sub.appendingPathComponent("neuf.txt"), atomically: true, encoding: .utf8)
        try await wait { !seen.isEmpty }
        #expect(seen == ["neuf.txt"])
    }

    @Test func eitherRuleCanBeEnoughAndOlderFoldersStillLoad() throws {
        var rules = WatchedFolder(url: folder)
        rules.extensions = ["pdf"]
        rules.nameContains = "facture"
        #expect(!rules.accepts(name: "facture.jpg", bytes: 1))
        rules.matchesAny = true
        #expect(rules.accepts(name: "facture.jpg", bytes: 1) && !rules.accepts(name: "photo.jpg", bytes: 1))
        rules.nameExcludes = "brouillon"
        #expect(!rules.accepts(name: "facture brouillon.pdf", bytes: 1))

        let old = Data(#"{"url":"file:///tmp/x/","includesSubfolders":true,"separateShelves":false,"extensions":["pdf"],"nameContains":"","minimumMegabytes":0}"#.utf8)
        let loaded = try JSONDecoder().decode(WatchedFolder.self, from: old)
        #expect(loaded.includesSubfolders && loaded.extensions == ["pdf"] && !loaded.matchesAny)
    }

    @Test func textKeepsItsFormattingAndLeavesAsText() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let styled = NSAttributedString(string: "Bonjour", attributes: [.font: NSFont.boldSystemFont(ofSize: 12)])
        let rtf = try #require(styled.rtf(from: NSRange(location: 0, length: 7)))
        board.setData(rtf, forType: .rtf)
        board.setString("Bonjour", forType: .string)
        let item = try #require(PasteboardIngester.extractItems(from: board, tempDirectory: folder).first)
        #expect(item.fileURL?.pathExtension == "rtf")

        for writer in [item.makePasteboardWriter(), item.makeClipboardWriter()] {
            board.clearContents()
            board.writeObjects([writer])
            #expect(board.string(forType: .string) == "Bonjour" && board.data(forType: .rtf) == rtf)
            #expect(board.types?.contains(.fileURL) == false)
        }
        // With other items, everything leaves as files
        #expect((item.makePasteboardWriter(inBatch: true) as? NSURL)?.pathExtension == "rtf")
    }

    @Test func oneShelfCanHaveItsOwnRules() throws {
        let shelf = store.createShelf(items: [try file("a.txt")])
        #expect(shelf.movesOnDragOut == nil)
        store.setMovesOnDragOut(true, for: shelf.id)
        store.setCloseAfterDragOut(.never, for: shelf.id)
        #expect(store.shelf(id: shelf.id)?.movesOnDragOut == true && store.shelf(id: shelf.id)?.closeAfterDragOut == .never)
        #expect(!preferences.movesOnDragOut)
    }

    @Test func resultsAreKeptInTheChosenFolder() async throws {
        let kept = folder.appendingPathComponent("résultats", isDirectory: true)
        try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
        preferences.resultsFolder = kept
        preferences.closesAfterAction = true
        let item = try file("a.txt")
        let shelf = store.createShelf(items: [item])
        var results: [ShelfItem] = []
        actions.onResults = { items, _, _ in results = items }
        actions.perform(.zip, on: [item], shelfID: shelf.id)
        try await wait { !results.isEmpty }
        #expect(results.first?.managedTemporaryURL == nil)
        #expect(FileManager.default.fileExists(atPath: kept.appendingPathComponent("a.zip").path))
        #expect(store.shelf(id: shelf.id) == nil)
    }

    @Test func guideShowsOnlyOnce() {
        #expect(preferences.takeFirstLaunch())
        #expect(!preferences.takeFirstLaunch())
    }

    @Test func receivedNamesStayInsidePosaFolder() throws {
        let item = try #require(PasteboardIngester.storeTemporary(Data("x".utf8), named: "../../evil.txt", in: folder))
        #expect(item.fileURL?.lastPathComponent == "evil.txt")
        #expect(item.fileURL?.path.contains("Reçus") == true || item.fileURL?.path.precomposedStringWithCanonicalMapping.contains("Reçus") == true)
    }

    @Test func previewsKeepTheirProportions() {
        let box = CGSize(width: 98, height: 82)
        let page = PreviewFit.size(of: CGSize(width: 595, height: 842), in: box)
        #expect(page.height == 82 && abs(page.width / page.height - 595.0 / 842.0) < 0.02)
        let photo = PreviewFit.size(of: CGSize(width: 1500, height: 1000), in: box)
        #expect(photo.width == 98 && abs(photo.width / photo.height - 1.5) < 0.03)
        #expect(PreviewFit.size(of: CGSize(width: 9000, height: 100), in: box).height > 40)
    }

    @Test func listLayoutStacksRowsAndScrollsPastNine() {
        let short = ShelfDetailLayout(count: 3, list: true)
        #expect(short.columns == 1 && !short.needsScrolling)
        #expect(short.tileOrigin(at: 2).y - short.tileOrigin(at: 1).y == Tokens.Layout.listRowHeight + Tokens.Layout.listGap)
        #expect(ShelfDetailLayout(count: 10, list: true).needsScrolling)
        #expect(short.cardSize.width <= ShelfDetailLayout.maxCardSize.width)
    }

    @Test func shelfSnapsOnlyCloseToAnEdge() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let far = ShelfPlacement.snapOffset(card: CGRect(x: 400, y: 300, width: 168, height: 168), in: screen)
        #expect(far == .zero)
        let near = CGRect(x: 6, y: 300, width: 168, height: 168)
        #expect(near.minX + ShelfPlacement.snapOffset(card: near, in: screen).x == ShelfPlacement.margin)
    }

    @Test func shakenShelfOpensBesideThePointer() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800), width = Tokens.Layout.floatingWidth
        for (x, side) in [(500.0, 1.0), (5, 1), (900, -1), (999, -1)] {
            let anchor = ShelfPlacement.anchor(besides: CGPoint(x: x, y: 400), cardWidth: width, in: screen)
            let card = CGRect(x: anchor.x - width / 2, y: 300, width: width, height: 100)
            #expect(anchor.y == 400 && (side > 0 ? card.minX - x : x - card.maxX) == Tokens.Layout.shakeGap)
            #expect(screen.contains(card) && Tokens.Layout.shakeGap > Tokens.Layout.magneticDropHalo)
        }
    }
    @Test func droppingOnAnOuterEdgeDocksButNotBetweenTwoScreens() {
        let left = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let right = CGRect(x: 1000, y: 0, width: 1000, height: 800)
        #expect(ShelfPlacement.dockEdge(mouse: CGPoint(x: 0, y: 400), screens: [left, right]) == .left)
        #expect(ShelfPlacement.dockEdge(mouse: CGPoint(x: 1999, y: 400), screens: [left, right]) == .right)
        #expect(ShelfPlacement.dockEdge(mouse: CGPoint(x: 999, y: 400), screens: [left, right]) == nil)
        #expect(ShelfPlacement.dockEdge(mouse: CGPoint(x: 500, y: 400), screens: [left, right]) == nil)
    }
}
