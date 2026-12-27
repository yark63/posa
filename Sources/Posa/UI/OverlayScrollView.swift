import AppKit

/// Thin scroll bar drawn over the content, even with a mouse plugged in: macOS then switches every scroll view
/// to its wide bar, which takes its width from the content and cuts the end of each line.
@MainActor
final class OverlayScrollView: NSScrollView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        super.scrollerStyle = .overlay
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override var scrollerStyle: NSScroller.Style {
        get { .overlay }
        set { super.scrollerStyle = .overlay }
    }
}
