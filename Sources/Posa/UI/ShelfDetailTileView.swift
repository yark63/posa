import AppKit
import Foundation

// MARK: - Subviews

@MainActor
final class FlippedGridView: NSView {
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class ShelfDetailTileView: NSView, HoverHighlight {
    let item: ShelfItem
    private let isList: Bool
    private let nameLabel = NSTextField(labelWithString: "")
    private let infoLabel = NSTextField(labelWithString: "")
    private let imageLayer = CALayer()
    private let iconView = NSImageView()
    private let badgeLabel = NSTextField(labelWithString: "")
    private var isSelected: Bool
    private var pictureSize: CGSize?
    private(set) var isHovered = false
    private var trackingArea: NSTrackingArea?
    private var mouseDownPoint: NSPoint?

    var onSelect: ((NSEvent.ModifierFlags) -> Void)?
    var onClickWithoutDrag: ((NSEvent.ModifierFlags) -> Void)?
    var onOpen: (() -> Void)?
    var onBeginDrag: ((NSEvent) -> Void)?
    var menuProvider: (() -> NSMenu?)?

    private var thumbFrame: NSRect {
        guard isList else { return bounds }
        let side = Tokens.Layout.listThumbSize
        return NSRect(x: 4, y: (bounds.height - side) / 2, width: side, height: side)
    }

    init(frame frameRect: NSRect, item: ShelfItem, isSelected: Bool, isList: Bool, scale: CGFloat) {
        self.item = item
        self.isList = isList
        self.isSelected = isSelected
        super.init(frame: frameRect)

        wantsLayer = true
        layer?.cornerRadius = Tokens.Layout.tileCornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 1.5
        toolTip = item.displayName

        setAccessibilityRole(.button)
        setAccessibilityLabel(item.displayName)

        imageLayer.cornerRadius = isList ? 5 : 0
        iconView.frame = isList ? thumbFrame : bounds.insetBy(dx: 6, dy: 8)
        if !isList { iconView.autoresizingMask = [.width, .height] }
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.imageAlignment = .alignCenter
        addSubview(iconView)

        if isList {
            buildRowLabels()
        } else if !item.isImageFile {
            // Folders all share the same icon: only their name tells them apart
            badgeLabel.stringValue = item.isDirectory
                ? " \(item.displayName) "
                : " \(String(item.fileExtensionLabel.prefix(5))) "
            badgeLabel.lineBreakMode = .byTruncatingTail
            badgeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            badgeLabel.font = NSFont.systemFont(ofSize: 8, weight: .semibold)
            badgeLabel.textColor = .white
            badgeLabel.backgroundColor = NSColor(white: 0.08, alpha: 0.68)
            badgeLabel.drawsBackground = true
            badgeLabel.wantsLayer = true
            badgeLabel.layer?.cornerRadius = 3.5
            badgeLabel.layer?.cornerCurve = .continuous
            badgeLabel.layer?.masksToBounds = true
            badgeLabel.translatesAutoresizingMaskIntoConstraints = false
            addSubview(badgeLabel)

            NSLayoutConstraint.activate([
                badgeLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
                badgeLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
                badgeLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4)
            ])
        }

        applyColors()

        ThumbnailLoader.shared.loadThumbnail(
            for: item,
            pointSize: thumbFrame.size,
            scale: scale
        ) { [weak self] image, isPreview in
            if isPreview { self?.showPreview(image) } else { self?.iconView.image = image }
        }
    }

    /// Photos fill their tile, pages are shown whole.
    private func showPreview(_ image: NSImage) {
        guard let picture = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pictureSize = CGSize(width: picture.width, height: picture.height)
        iconView.isHidden = true
        if imageLayer.superlayer == nil { layer?.insertSublayer(imageLayer, at: 0) }
        imageLayer.contentsGravity = .resizeAspectFill
        imageLayer.masksToBounds = true
        if !item.isImageFile { imageLayer.cornerRadius = Tokens.Layout.tilePageRadius }
        imageLayer.contents = picture
        imageLayer.frame = pictureFrame
        CATransaction.commit()
    }

    private var pictureFrame: NSRect {
        guard let pictureSize, !item.isImageFile else { return thumbFrame }
        return PreviewFit.rect(of: pictureSize, in: isList ? thumbFrame : bounds.insetBy(dx: 5, dy: 5))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func layout() {
        super.layout()
        imageLayer.frame = pictureFrame
    }

    private func buildRowLabels() {
        nameLabel.stringValue = item.displayName
        nameLabel.font = Tokens.Typography.textFileName
        nameLabel.textColor = Tokens.Color.inkPrimary
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let size = item.byteSize > 0 ? Shelf.formatBytes(item.byteSize, isPartial: item.sizeIsPartial) : item.fileExtensionLabel
        infoLabel.stringValue = size
        if item.isImageFile, let url = item.fileURL {
            // Read away from the main thread: the file may be on a slow disk
            Task { [weak self] in
                guard let pixels = await Task.detached(operation: { ImageProcessor.pixelSize(of: url) }).value else { return }
                self?.infoLabel.stringValue = "\(Int(pixels.width)) × \(Int(pixels.height)) · \(size)"
            }
        }
        infoLabel.font = Tokens.Typography.textMeta
        infoLabel.textColor = Tokens.Color.inkSecondary
        for label in [nameLabel, infoLabel] {
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
            label.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            nameLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Tokens.Layout.listThumbSize + 12),
            infoLabel.leadingAnchor.constraint(greaterThanOrEqualTo: nameLabel.trailingAnchor, constant: 8),
            infoLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8)
        ])
    }

    func setSelected(_ selected: Bool) {
        isSelected = selected
        applyColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        HoverFocus.enter(self)
        isHovered = true
        applyColors()
    }

    override func mouseExited(with event: NSEvent) {
        endHover()
    }

    func endHover() {
        guard isHovered else { return }
        isHovered = false
        applyColors()
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            // List rows stay bare until they are hovered or selected
            let isBare = isList && !isSelected && !isHovered
            layer?.backgroundColor = isBare ? NSColor.clear.cgColor : Tokens.Color.surfaceTile.cgColor
            if isSelected {
                layer?.borderColor = Tokens.Color.accentActive.cgColor
            } else if isBare {
                layer?.borderColor = NSColor.clear.cgColor
            } else if isHovered {
                layer?.borderColor = Tokens.Color.borderGlass.cgColor
            } else {
                layer?.borderColor = Tokens.Color.borderTile.cgColor
            }
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The icon and badge never take clicks: the whole tile is one drag source.
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        onSelect?(event.modifierFlags)
        if event.clickCount == 2 { onOpen?() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint else { return }
        let current = convert(event.locationInWindow, from: nil)
        guard hypot(current.x - start.x, current.y - start.y) >= 4.0 else { return }
        mouseDownPoint = nil

        onBeginDrag?(event)
    }

    override func mouseUp(with event: NSEvent) {
        if mouseDownPoint != nil, event.clickCount == 1 { onClickWithoutDrag?(event.modifierFlags) }
        mouseDownPoint = nil
    }

    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }
}

@MainActor
final class SubtleTextButton: NSButton {
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    init(title: String, symbolName: String) {
        super.init(frame: .zero)
        isBordered = false
        self.title = " \(title)"
        font = Tokens.Typography.rounded(ofSize: 11.5, weight: .semibold)
        image = NSImage(systemSymbolName: symbolName, accessibilityDescription: title)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        imagePosition = .imageLeading
        applyState()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { isHovered = true; applyState() }
    override func mouseExited(with event: NSEvent) { isHovered = false; applyState() }

    private func applyState() {
        contentTintColor = isHovered ? Tokens.Color.inkPrimary : Tokens.Color.accentActive
    }
}
