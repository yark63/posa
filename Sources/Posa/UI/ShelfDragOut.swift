import AppKit

/// Dragging files out of a shelf, the same from the floating shelf and from the notch.
@MainActor
enum ShelfDragOut {
    static func begin(_ items: [ShelfItem], from view: NSView & NSDraggingSource, with event: NSEvent, iconSide: CGFloat) {
        let pointer = view.convert(event.locationInWindow, from: nil)
        let dragged = items.enumerated().map { index, item in
            let dragItem = NSDraggingItem(pasteboardWriter: item.makePasteboardWriter(inBatch: items.count > 1))
            let offset = CGFloat(min(index, 4)) * 3
            let image = item.fileURL.map { NSWorkspace.shared.icon(forFile: $0.path) }
                ?? NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil) ?? NSImage()
            image.size = CGSize(width: iconSide, height: iconSide)
            dragItem.setDraggingFrame(
                NSRect(x: pointer.x - iconSide / 2 + offset, y: pointer.y - iconSide / 2 - offset, width: iconSide, height: iconSide),
                contents: image
            )
            return dragItem
        }
        view.beginDraggingSession(with: dragged, event: event, source: view)
    }

    /// Originals stay in their folder unless the user ticked "Déplacer".
    static func operations(moving: Bool, in context: NSDraggingContext) -> NSDragOperation {
        moving && context == .outsideApplication ? [.move, .copy, .generic] : .copy
    }
}
