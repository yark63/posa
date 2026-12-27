import AppKit
import Foundation
import ImageIO
import Testing
@testable import PosaCore

/// The smaller defects of the second code review, fixed after 0.4.2.
@MainActor
@Suite("Bonus fixes")
struct BonusFixesTests {
    private func withFolder(_ body: @MainActor (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "posa-bonus-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder)
    }

    private func write(_ text: String, _ name: String, in folder: URL) throws -> URL {
        let url = folder.appending(path: name)
        try Data(text.utf8).write(to: url)
        return url
    }

    /// A picture file holding `count` frames or pages.
    private func pictures(_ name: String, type: String, count: Int, in folder: URL) throws -> URL {
        let url = folder.appending(path: name)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, type as CFString, count, nil))
        for index in 0..<count {
            let context = try #require(CGContext(
                data: nil, width: 20, height: 20, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ))
            context.setFillColor(CGColor(gray: CGFloat(index) / CGFloat(count), alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
            CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        }
        try #require(CGImageDestinationFinalize(destination))
        return url
    }

    private func link(_ index: Int) -> ShelfItem { .fromWebURL(URL(string: "https://example.com/\(index)")!) }

    // MARK: - Files and data

    @Test func anEditedFileGetsANewPreview() async throws {
        try await withFolder { folder in
            let item = ShelfItem.fromFileURL(try write("un", "note.txt", in: folder))
            func key() -> String { ThumbnailLoader.cacheKey(for: item, pointSize: CGSize(width: 40, height: 40), scale: 2) }
            let before = key()
            #expect(key() == before)
            _ = try write("deux et plus", "note.txt", in: folder)
            #expect(key() != before)
        }
    }

    @Test func aHugeFolderSaysItsSizeIsPartialEvenAfterARelaunch() async throws {
        try await withFolder { root in
            let big = root.appending(path: "gros"), small = root.appending(path: "petit")
            for folder in [big, small] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
            // Away from the main thread: the tests of animations run at the same time
            try await Task.detached {
                for index in 0...1500 { try Data("x".utf8).write(to: big.appending(path: "\(index)")) }
            }.value
            _ = try write("x", "seul", in: small)
            let items = [ShelfItem.fromFileURL(big), .fromFileURL(small)]
            #expect(items.map(\.sizeIsPartial) == [true, false])
            #expect(Shelf(items: items).formattedSize.hasPrefix("+ de "))
            #expect(!Shelf(items: [items[1]]).formattedSize.hasPrefix("+"))

            let archive = RecentShelvesArchive(fileURL: root.appending(path: "recent.json"))
            archive.save([Shelf(items: items)])
            #expect(archive.load().first?.items.map(\.sizeIsPartial) == [true, false])
        }
    }

    @Test func onlyWebLinksComeBackFromTheArchive() async throws {
        try await withFolder { root in
            let file = root.appending(path: "recent.json")
            RecentShelvesArchive(fileURL: file).save([Shelf(items: [link(1), link(2)])])
            let text = try String(contentsOf: file, encoding: .utf8)
            let altered = text.replacingOccurrences(of: "https:\\/\\/example.com\\/2", with: "ssh:\\/\\/example.com\\/2")
            #expect(altered != text)
            try altered.write(to: file, atomically: true, encoding: .utf8)
            #expect(RecentShelvesArchive(fileURL: file).load().first?.items.map(\.dedupKey) == ["url://https://example.com/1"])
        }
    }

    @Test func undoLeavesOutMissingFilesAndKeepsWhatCannotReopen() {
        let store = ShelfStore()
        let older = store.createShelf(items: [link(1), link(2)]), newer = store.createShelf(items: [link(3)])
        store.closeShelf(older.id)
        store.closeShelf(newer.id)
        let gone: Set<String> = [link(2).dedupKey, link(3).dedupKey]

        store.undo { !gone.contains($0.dedupKey) }
        #expect(store.shelves.map(\.id) == [older.id] && store.shelves[0].items.count == 1)
        #expect(store.recentShelves.map(\.id) == [newer.id])
        #expect(store.undo { !gone.contains($0.dedupKey) } == nil && store.canUndo)
        store.undo()
        #expect(store.shelves.map(\.id) == [older.id, newer.id])
    }

    // MARK: - Actions

    @Test func onlyTheFilesReallyHandledLeaveTheShelf() async throws {
        try await withFolder { root in
            let good = try pictures("bonne.png", type: "public.png", count: 1, in: root)
            let broken = try write("pas une image", "abîmée.png", in: root), other = try write("x", "contrat.pdf", in: root)
            let outcome = try FileActionRunner.run(.convert(.jpeg), on: [good, broken, other], workspace: root)
            #expect(outcome.createdFiles.count == 1 && outcome.failures.count == 1)
            #expect(outcome.processed == [good])
        }
    }

    @Test func animationsAndSeveralPagesAreReported() async throws {
        try await withFolder { root in
            let moving = try pictures("anime.gif", type: "com.compuserve.gif", count: 3, in: root)
            let pages = try pictures("pages.tiff", type: "public.tiff", count: 2, in: root)
            let still = try pictures("fixe.png", type: "public.png", count: 1, in: root)
            let photo = try pictures("photo.jpg", type: "public.jpeg", count: 1, in: root)
            #expect(ImageProcessor.pictureCount(of: moving) == 3)
            for action in [FileAction.convert(.png), .resize(maxSide: 10), .makePDF, .stitch(.vertical)] {
                let outcome = try FileActionRunner.run(action, on: [moving, still, photo, pages], workspace: root)
                #expect(outcome.firstPictureOnly == ["anime.gif", "pages.tiff"], "\(action.label)")
            }
            // Either every picture is still there, or the loss is told
            let cleaned = try FileActionRunner.run(.removeMetadata, on: [moving], workspace: root)
            let result = try #require(cleaned.createdFiles.first)
            #expect((ImageProcessor.pictureCount(of: result) == 3) == cleaned.firstPictureOnly.isEmpty)
        }
    }

    @Test func renamingParksOnlyNamesThatWaitForEachOther() async throws {
        try await withFolder { root in
            // 1 -> 2 -> 3 -> 4 needs no temporary name; the swap does
            let chain = try (1...3).map { try write("\($0)", "f \($0).txt", in: root) }
            let moves = try BatchRename.number(base: "f", start: 2).apply(to: chain)
            #expect(moves.count == 3)
            #expect(try (2...4).map { try String(contentsOf: root.appending(path: "f \($0).txt"), encoding: .utf8) } == ["1", "2", "3"])

            let second = root.appending(path: "f 3.txt"), first = root.appending(path: "f 2.txt")
            _ = try BatchRename.number(base: "f", start: 2).apply(to: [second, first])
            #expect(try String(contentsOf: first, encoding: .utf8) == "2" && String(contentsOf: second, encoding: .utf8) == "1")

            _ = try BatchRename.replace(find: "f", with: "F").apply(to: [first])
            let names = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
            #expect(names == ["F 2.txt", "f 3.txt", "f 4.txt"])
        }
    }

    @Test func aFailedRenamePutsEverythingBack() async throws {
        try await withFolder { root in
            let locked = root.appending(path: "verrou")
            try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
            let free = try write("a", "a.txt", in: root), stuck = try write("b", "b.txt", in: locked)
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
            #expect(throws: (any Error).self) { try BatchRename.affix(prefix: "x", suffix: "").apply(to: [free, stuck]) }
            #expect(FileManager.default.fileExists(atPath: free.path) && FileManager.default.fileExists(atPath: stuck.path))
        }
    }

    @Test func aStuckScriptStopsWithWhatItLaunched() async throws {
        try await withFolder { root in
            let pid = root.appending(path: "pid"), script = root.appending(path: "Bloqué")
            // Ignores the polite signal, like its child
            try "#!/bin/sh\ntrap '' TERM\nsleep 60 &\necho $! > '\(pid.path)'\nwait\nsleep 60\n".write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
            let task = Task { try await ScriptLibrary.run(script, on: []) }
            var child: Int32?
            for _ in 0..<100 where child == nil {
                try await Task.sleep(for: .milliseconds(30))
                child = (try? String(contentsOf: pid, encoding: .utf8)).flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            }
            let launched = try #require(child)
            #expect(kill(launched, 0) == 0)
            task.cancel()
            await #expect(throws: CancellationError.self) { try await task.value }
            for _ in 0..<50 where kill(launched, 0) == 0 { try await Task.sleep(for: .milliseconds(20)) }
            #expect(kill(launched, 0) != 0)
        }
    }

    @Test func aScriptCancelledBeforeItStartsNeverRuns() async throws {
        try await withFolder { root in
            let trace = root.appending(path: "a-tourné"), script = root.appending(path: "Trace")
            try "#!/bin/sh\ntouch '\(trace.path)'\n".write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
            let task = Task {
                while !Task.isCancelled { await Task.yield() }
                try await ScriptLibrary.run(script, on: [])
            }
            task.cancel()
            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(!FileManager.default.fileExists(atPath: trace.path))
        }
    }
}
