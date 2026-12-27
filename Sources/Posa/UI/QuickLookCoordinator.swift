import AppKit
import Quartz

/// Bridges `ShelfItem` arrays to macOS native Quick Look (`QLPreviewPanel`) when the user presses Space.
@MainActor
public final class QuickLookCoordinator: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    public static let shared = QuickLookCoordinator()

    private var previewURLs: [URL] = []

    private override init() {
        super.init()
    }

    /// Position among the previewable files of the item at `index` in the shelf: web links have no preview.
    static func previewIndex(of index: Int, in items: [ShelfItem]) -> Int {
        let files = items.count { $0.fileURL != nil }
        return max(0, min(items.prefix(max(0, index)).count { $0.fileURL != nil }, files - 1))
    }

    /// Toggles Quick Look for the given shelf items, starting at the one at `selectedIndex` in `items`.
    public func togglePreview(items: [ShelfItem], selectedIndex: Int = 0) {
        let urls = items.compactMap(\.fileURL)
        guard !urls.isEmpty, let panel = QLPreviewPanel.shared() else { return }

        if panel.isVisible {
            panel.orderOut(nil)
            return
        }

        previewURLs = urls
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
        panel.currentPreviewItemIndex = Self.previewIndex(of: selectedIndex, in: items)
        panel.makeKeyAndOrderFront(nil)
    }

    public func closeIfVisible() {
        if let panel = QLPreviewPanel.shared(), panel.isVisible {
            panel.orderOut(nil)
        }
        previewURLs.removeAll(keepingCapacity: false)
    }

    // MARK: - QLPreviewPanelDataSource

    public nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated {
            previewURLs.count
        }
    }

    public nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        let url: URL? = MainActor.assumeIsolated {
            guard index >= 0, index < previewURLs.count else { return nil }
            return previewURLs[index]
        }
        return url as NSURL?
    }
}
