import Foundation
import Testing
@testable import PosaCore

@MainActor
@Suite("ShelfStore & ShelfItem")
struct ShelfStoreTests {

    @Test("Creates a shelf and deduplicates identical file URLs")
    func deduplicatesFiles() {
        let store = ShelfStore()
        let urlA = URL(fileURLWithPath: "/tmp/posa-test-a.txt")
        let urlB = URL(fileURLWithPath: "/tmp/posa-test-b.txt")

        let itemA1 = ShelfItem(kind: .file(url: urlA, isDirectory: false, isManagedTemporary: false), displayName: "posa-test-a.txt", byteSize: 1200)
        let itemA2 = ShelfItem(kind: .file(url: urlA, isDirectory: false, isManagedTemporary: false), displayName: "posa-test-a.txt", byteSize: 1200)
        let itemB = ShelfItem(kind: .file(url: urlB, isDirectory: false, isManagedTemporary: false), displayName: "posa-test-b.txt", byteSize: 800)

        let shelf = store.createShelf(items: [itemA1, itemA2])
        #expect(shelf.items.count == 1)
        #expect(shelf.totalBytes == 1200)

        let added = store.addItems([itemA2, itemB], to: shelf.id)
        #expect(added == 1)
        #expect(store.shelf(id: shelf.id)?.items.count == 2)
        #expect(store.shelf(id: shelf.id)?.totalBytes == 2000)
    }

    @Test("Closing a non-empty shelf supports Cmd+Z reopen, empty shelves do not clutter undo")
    func closeAndUndoReopen() {
        let store = ShelfStore()
        let emptyShelf = store.createShelf()
        store.closeShelf(emptyShelf.id)
        #expect(!store.canUndo)

        let item = ShelfItem.fromWebURL(URL(string: "https://apple.com")!, title: "Apple")
        let fullShelf = store.createShelf(items: [item])
        store.setDockEdge(.right, for: fullShelf.id)
        store.closeShelf(fullShelf.id)

        #expect(store.shelves.isEmpty)
        #expect(store.canUndo)

        let result = store.undo()
        guard case .reopenedShelf(let reopened) = result else {
            Issue.record("Expected reopenedShelf undo result")
            return
        }
        #expect(reopened.id == fullShelf.id)
        #expect(reopened.items == [item])
        #expect(reopened.dockEdge == nil) // undocked when reopened
        #expect(store.shelves.count == 1)
    }

    @Test("Removing an item never deletes original user files and can be undone")
    func removeItemNeverDeletesOriginalAndUndoes() {
        var cleanedPaths: [URL] = []
        let store = ShelfStore(maxUndoDepth: 2) { url in
            cleanedPaths.append(url)
        }

        let originalURL = URL(fileURLWithPath: "/Users/exemple/Documents/important.pdf")
        let originalItem = ShelfItem(
            kind: .file(url: originalURL, isDirectory: false, isManagedTemporary: false),
            displayName: "important.pdf",
            byteSize: 4096
        )

        let shelf = store.createShelf(items: [originalItem])
        let removed = store.removeItem(originalItem.id, from: shelf.id)
        #expect(removed?.id == originalItem.id)
        #expect(store.shelf(id: shelf.id)?.items.isEmpty == true)

        // Evict undo stack by pushing more actions, then cleanup all
        store.cleanupAllManagedTemporaryFiles()
        #expect(cleanedPaths.isEmpty) // Original user file MUST NEVER be passed to cleanup

        // Undo restores the item back into the shelf
        let result = store.undo()
        guard case .restoredItem(let restored, let restoredShelfID) = result else {
            Issue.record("Expected restoredItem undo result")
            return
        }
        #expect(restored.id == originalItem.id)
        #expect(restoredShelfID == shelf.id)
        #expect(store.shelf(id: shelf.id)?.items.count == 1)
    }

    @Test("Managed temporary files are cleaned up when evicted from undo stack")
    func managedTempFilesCleanedOnEviction() {
        var cleanedPaths: [URL] = []
        let store = ShelfStore(maxUndoDepth: 1) { url in
            cleanedPaths.append(url)
        }

        let temp1 = URL(fileURLWithPath: "/tmp/Posa/Capture-1.png")
        let temp2 = URL(fileURLWithPath: "/tmp/Posa/Capture-2.png")

        let item1 = ShelfItem(kind: .file(url: temp1, isDirectory: false, isManagedTemporary: true), displayName: "Capture-1.png", byteSize: 500)
        let item2 = ShelfItem(kind: .file(url: temp2, isDirectory: false, isManagedTemporary: true), displayName: "Capture-2.png", byteSize: 500)

        let s1 = store.createShelf(items: [item1])
        store.closeShelf(s1.id)
        #expect(cleanedPaths.isEmpty) // still recoverable via Cmd+Z

        let s2 = store.createShelf(items: [item2])
        store.closeShelf(s2.id) // evicts s1 since maxUndoDepth == 1
        #expect(cleanedPaths == [temp1])

        store.cleanupAllManagedTemporaryFiles()
        #expect(cleanedPaths.contains(temp2))
    }

    @Test("Multi-shelf isolation and presentation switching")
    func multiShelfAndPresentation() {
        let store = ShelfStore()
        let item1 = ShelfItem.fromText("Bonjour Posa")
        let item2 = ShelfItem.fromText("Deuxième note")

        let notch = store.createShelf(items: [item1], presentation: .notch)
        let floating = store.createShelf(items: [item2], presentation: .floating)

        #expect(store.notchShelf()?.id == notch.id)
        #expect(store.shelves.count == 2)
        #expect(notch.formattedCount == "1 élément")
        #expect(floating.formattedCount == "1 élément")

        store.setPresentation(.floating, for: notch.id)
        #expect(store.notchShelf() == nil)
    }

    @Test("Reads real file size without modifying file")
    func realFileSizeCheck() throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("posa-unit-\(UUID().uuidString).txt")
        let payload = Data("Posa reference test".utf8)
        try payload.write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let item = ShelfItem.fromFileURL(tempURL, isManagedTemporary: false)
        #expect(item.byteSize == Int64(payload.count))
        #expect(item.managedTemporaryURL == nil)
        #expect(item.fileExtensionLabel == "TXT")
        #expect(!item.isImageFile)
    }

    @Test("Identifies image files for full-bleed photo previews")
    func detectsImageFiles() {
        let photo = ShelfItem(kind: .file(url: URL(fileURLWithPath: "/tmp/portrait.jpg"), isDirectory: false, isManagedTemporary: false), displayName: "portrait.jpg", byteSize: 100)
        let heic = ShelfItem(kind: .file(url: URL(fileURLWithPath: "/tmp/shot.heic"), isDirectory: false, isManagedTemporary: false), displayName: "shot.heic", byteSize: 100)
        let pdf = ShelfItem(kind: .file(url: URL(fileURLWithPath: "/tmp/facture.pdf"), isDirectory: false, isManagedTemporary: false), displayName: "facture.pdf", byteSize: 100)
        let folder = ShelfItem(kind: .file(url: URL(fileURLWithPath: "/tmp/photos.jpg"), isDirectory: true, isManagedTemporary: false), displayName: "photos.jpg", byteSize: 0)

        #expect(photo.isImageFile)
        #expect(heic.isImageFile)
        #expect(!pdf.isImageFile)
        #expect(!folder.isImageFile)
    }
}
