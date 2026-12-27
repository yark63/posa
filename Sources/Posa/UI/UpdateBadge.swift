import AppKit

/// Small red dot: a new version is waiting. The only red dot in Posa, never used for anything else.
@MainActor
final class UpdateBadge: NSView {
    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Tokens.Layout.updateBadgeSize, height: Tokens.Layout.updateBadgeSize))
        wantsLayer = true
        layer?.cornerRadius = Tokens.Layout.updateBadgeSize / 2
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: Tokens.Layout.updateBadgeSize).isActive = true
        heightAnchor.constraint(equalToConstant: Tokens.Layout.updateBadgeSize).isActive = true
        applyColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
    /// Clicks and drops go to what is behind.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); applyColor() }

    private func applyColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = Tokens.Color.updateBadge.cgColor }
    }

    /// Center of the dot: the icon's top right corner, lowered when a tall icon would push it out of the bar.
    static func center(on icon: NSSize, barHeight: CGFloat = NSStatusBar.system.thickness) -> NSPoint {
        NSPoint(x: icon.width, y: min(icon.height, (icon.height + barHeight - Tokens.Layout.updateBadgeSize) / 2))
    }

    /// The same menu bar icon with a clear ring at its top right corner, so the dot stays apart from it.
    static func makeRoom(in icon: NSImage) -> NSImage {
        let size = icon.size, center = center(on: size)
        let image = NSImage(size: size, flipped: false) { rect in
            icon.draw(in: rect)
            let radius = Tokens.Layout.updateBadgeSize / 2 + Tokens.Layout.updateBadgeGap
            NSGraphicsContext.current?.compositingOperation = .clear
            NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)).fill()
            return true
        }
        image.isTemplate = icon.isTemplate
        image.accessibilityDescription = icon.accessibilityDescription
        return image
    }
}
