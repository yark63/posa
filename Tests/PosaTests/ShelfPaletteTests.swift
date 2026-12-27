import AppKit
import Testing
@testable import PosaCore

@MainActor
struct ShelfPaletteTests {
    private let store = ShelfStore()
    private let actions: ShelfActionController
    private let items = ["a.png", "b.jpg", "c.txt"].map { ShelfItem.fromFileURL(URL(filePath: "/tmp/posa-palette/\($0)")) }

    init() {
        actions = ShelfActionController(store: store, preferences: PreferencesStore(defaults: makeTestDefaults()))
    }

    private func leaves(_ entries: [NSMenuItem]) -> Set<String> {
        entries.reduce(into: []) { found, entry in
            if let submenu = entry.submenu {
                (submenu as? LazyMenu)?.menuNeedsUpdate(submenu)
                found.formUnion(leaves(submenu.items))
            } else if entry is ActionMenuItem {
                found.insert(entry.title)
            }
        }
    }

    private func palette(_ shelf: Shelf) -> ShelfActionPalettePanel {
        let id = shelf.id
        return ShelfActionPalettePanel(
            shelf: shelf, items: shelf.items, movesOnDragOut: false, anchorCardRect: .zero,
            callbacks: .init(
                onPerformAction: { _ in }, onQuickLook: {}, onCopy: {}, onCopyToFolder: {}, onPaste: {}, onToggleMoveMode: { _ in },
                onSetColor: { store.setColor($0, for: id) }, onTogglePin: {}, onDock: {}, onClearOrClose: {}, onOpenPreferences: {},
                imageEntries: { actions.paletteImages(for: id, items: items) },
                otherEntries: { actions.paletteOthers(for: id, items: items) { nil } },
                optionEntries: { actions.paletteOptions(for: id) }
            ), onDismiss: {}
        )
    }

    private func controls(in view: NSView) -> [MenuControl] {
        view.subviews.flatMap { ($0 as? MenuControl).map { [$0] } ?? controls(in: $0) }
    }

    private func titles(_ panel: ShelfActionPalettePanel) -> [String] {
        controls(in: panel.contentView!).compactMap { $0.accessibilityLabel() }
    }

    private func press(_ title: String, in panel: ShelfActionPalettePanel) async throws {
        let row = try #require(controls(in: panel.contentView!).first { $0.accessibilityLabel() == title })
        #expect(row.accessibilityPerformPress())
        try await Task.sleep(for: .milliseconds(50))
    }

    /// The two menus must offer the same things: a function only reachable by right-click would be lost for most people.
    @Test func everyFunctionOfTheRightClickMenuHasAPlace() throws {
        let shelf = store.createShelf(items: items)
        let full = leaves(try #require(actions.menu(for: shelf.id, items: items)).items)
        let pages = leaves(
            actions.paletteImages(for: shelf.id, items: items) + actions.paletteOthers(for: shelf.id, items: items) { nil }
                + actions.paletteOptions(for: shelf.id)
        )
        // First page, or named differently there
        let elsewhere: Set<String> = Set([
            "AirDrop", "Coup d'œil", "Copier les 3 éléments", "Copier vers…", FileAction.zip.label, "Vider l'étagère", "Ranger au bord",
            "Fermer l'étagère", "Épingler dans la liste", "Déplacer au lieu de copier en sortant", "Aucune"
        ]).union(ShelfColor.allCases.map(\.label)).union(ImageFormat.allCases.map(\.label))
        #expect(full.subtracting(pages).subtracting(elsewhere) == [])
        for format in ImageFormat.allCases { #expect(pages.contains(FileAction.convert(format).label)) }
    }

    @Test func pagesOpenInPlaceAndComeBack() async throws {
        let panel = palette(store.createShelf(items: items))
        defer { panel.dismiss() }
        let first = titles(panel), height = panel.frame.height, top = panel.frame.maxY
        try await press("Images", in: panel)
        #expect(titles(panel).first == "Retour, Images")
        #expect(panel.frame.height != height && panel.frame.width == Tokens.Layout.paletteWidth)
        #expect(abs(panel.frame.maxY - top) <= 1)
        try await press("Retour, Images", in: panel)
        #expect(titles(panel) == first && panel.frame.height == height)
    }

    @Test func imagesPageOnlyWithImagesAndEmptyShelfKeepsItsWayOut() {
        #expect(titles(palette(store.createShelf(items: items))).contains("Images"))
        #expect(!titles(palette(store.createShelf(items: [items[2]]))).contains("Images"))
        let empty = titles(palette(Shelf()))
        #expect(empty.contains("Coller le presse-papiers") && empty.contains("Fermer l'étagère") && !empty.contains("Vider l'étagère"))
    }

    @Test func contentNeverOverflowsTheMenu() async throws {
        let panel = palette(store.createShelf(items: items))
        defer { panel.dismiss() }
        for page in ["Images", "Autres actions", "Couleur et options"] {
            try await press(page, in: panel)
            #expect(panel.contentView!.fittingSize.width <= Tokens.Layout.paletteWidth, "\(page)")
            try await press("Retour, \(page)", in: panel)
        }
    }

    @Test func typedPaletteExcludesFirstPageActionsAndAdaptsStitchToImageCount() {
        let singleShelf = store.createShelf(items: [items[0]])
        let singleOtherTitles = Set(actions.paletteOthers(for: singleShelf.id, items: [items[0]]) { nil }.map(\.title))
        #expect(!singleOtherTitles.contains("Coup d'œil"))
        #expect(!singleOtherTitles.contains("Copier"))
        #expect(!singleOtherTitles.contains("Copier vers…"))
        #expect(!singleOtherTitles.contains(FileAction.zip.label))
        #expect(!singleOtherTitles.contains("Images"))
        #expect(!singleOtherTitles.contains("Mes actions"))

        let singleImageTitles = Set(actions.paletteImages(for: singleShelf.id, items: [items[0]]).map(\.title))
        #expect(singleImageTitles.contains("Réduire la taille"))
        #expect(!singleImageTitles.contains("Assembler"))

        let multiShelf = store.createShelf(items: items)
        let multiImageTitles = Set(actions.paletteImages(for: multiShelf.id, items: items).map(\.title))
        #expect(multiImageTitles.contains("Assembler"))
    }
}
