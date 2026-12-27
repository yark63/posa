import AppKit
import Foundation

// MARK: - Front of the pocket (label and buttons), which opens into the detail grid

@MainActor
final class FrostedSquareCardView: PocketGlassView, NSDraggingSource {
    private var shelf: Shelf
    private var isDetailExpanded = false
    private var selectedIndex = 0
    private var isDragHighlighted = false

    private let integratedCloseButton = CircleGlyphButton(symbolName: "xmark", tooltip: "Fermer l'étagère (Échap · ⌥-clic pour vider)", pointSize: 9, circleSide: Tokens.Layout.closeButtonSize)
    private var cardHoverArea: NSTrackingArea?
    private var isCardHovered = false
    private var detailProgress: CGFloat = 0

    private let stackContainer = NSView()
    private let countLabel = NSTextField(labelWithString: "")
    private let sizeLabel = NSTextField(labelWithString: "")
    private let lipActionButton = CircleGlyphButton(symbolName: "ellipsis", tooltip: "Actions rapides", pointSize: 11.5, circleSide: Tokens.Layout.lipActionChipSize)

    private let detailContainer = NSView()
    private let backToStackButton = SubtleTextButton(title: "Pile", symbolName: "chevron.left")
    private let detailCountLabel = NSTextField(labelWithString: "")
    private let scrollView = NSScrollView()
    private let gridContainer = FlippedGridView()
    private var detailLayout = ShelfDetailLayout(count: 0)
    private var tiles: [ShelfDetailTileView] = []
    private var tilesDirty = true
    var builtTileCount: Int { tiles.count }
    private let layoutButton = CircleGlyphButton(symbolName: "list.bullet", tooltip: "Afficher en liste", pointSize: 10.5)
    private var selection = Set<UUID>()
    private var moveStart: (mouse: NSPoint, origin: NSPoint)?

    var showsList = false {
        didSet {
            if showsList != oldValue { tilesDirty = true }
            layoutButton.setSymbol(showsList ? "square.grid.2x2" : "list.bullet")
            layoutButton.toolTip = showsList ? "Afficher en grille" : "Afficher en liste"
        }
    }
    var movesOnDragOut = false
    var docksOnDoubleClick = true
    var snapsToEdges = false
    var message: String? { didSet { updateLabels() } }
    var emptyHint: String? { didSet { updateLabels() } }
    var menuProvider: (([ShelfItem]) -> NSMenu?)?
    var onOpenIndex: ((Int) -> Void)?
    var onToggleList: (() -> Void)?
    var onDragOutEnded: (([ShelfItem], NSDragOperation) -> Void)?
    var onDroppedAtEdge: ((DockEdge) -> Void)?
    private var draggedItems: [ShelfItem] = []

    /// In shelf order. Falls back to the keyboard position when nothing is explicitly selected.
    var selectedItems: [ShelfItem] {
        let chosen = shelf.items.filter { selection.contains($0.id) }
        if chosen.isEmpty, shelf.items.indices.contains(selectedIndex) { return [shelf.items[selectedIndex]] }
        return chosen
    }

    var onDropItems: (([ShelfItem]) -> Void)?
    var onRemoveItem: ((UUID) -> Void)?
    var onCloseRequested: (() -> Void)?
    var onToggleDetail: ((Bool) -> Void)?
    var onSelectIndex: ((Int) -> Void)?
    var onQuickLookIndex: ((Int) -> Void)?
    var onDockRequested: (() -> Void)?
    var onDragHoverChanged: ((Bool) -> Void)?
    var onToggleQuickActions: (() -> Void)?
    var onGlassChanged: ((ShelfColor?, Bool) -> Void)?
    private var labelsEnd: NSLayoutConstraint?

    init(shelf: Shelf) {
        self.shelf = shelf
        super.init(frame: .zero)

        registerForDraggedTypes(PasteboardIngester.supportedPasteboardTypes)
        buildHierarchy()
        applyAppearance()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAccessibilityChange),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func layout() {
        super.layout()
        placeCloseButton()
        window?.invalidateCursorRects(for: self)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        // Clear visual cursor feedback: open hand on top handle bar & bottom lip -> moves the shelf case!
        if !isDetailExpanded {
            let right = shelf.isEmpty ? integratedCloseButton.frame.minX : lipActionButton.frame.minX
            addCursorRect(NSRect(x: 0, y: 0, width: max(0, right), height: bounds.height), cursor: .openHand)
        } else {
            let headerRect = NSRect(
                x: backToStackButton.frame.maxX + 4,
                y: bounds.height - Tokens.Layout.detailPadding - Tokens.Layout.detailHeaderHeight,
                width: max(0, layoutButton.frame.minX - backToStackButton.frame.maxX - 8),
                height: Tokens.Layout.detailHeaderHeight + Tokens.Layout.detailPadding
            )
            addCursorRect(headerRect, cursor: .openHand)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let cardHoverArea { removeTrackingArea(cardHoverArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        cardHoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isCardHovered = true
        applyAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isCardHovered = false
        applyAppearance()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Priority hit-testing: integrated close × FIRST (with generous corner target), then buttons & previews; everything else moves the shelf!
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard bounds.contains(convert(point, from: superview)) else { return nil }
        let local = convert(point, from: superview)
        if integratedCloseButton.frame.contains(local) {
            return integratedCloseButton
        }
        guard let hit = super.hitTest(point) else { return nil }
        if hit is NSButton || hit === layoutButton || hit === lipActionButton || hit === integratedCloseButton || hit.isDescendant(of: scrollView) {
            return hit
        }
        return self
    }

    // Moving the shelf by hand (rather than `performDrag`) allows snapping and docking on release

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, docksOnDoubleClick {
            moveStart = nil
            onDockRequested?()
        } else if let window {
            window.makeKey()
            moveStart = (NSEvent.mouseLocation, window.frame.origin)
            NSCursor.closedHand.push()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let moveStart, let panel = window as? FloatingShelfPanel else { return }
        let mouse = NSEvent.mouseLocation
        var origin = NSPoint(
            x: (moveStart.origin.x + mouse.x - moveStart.mouse.x).rounded(),
            y: (moveStart.origin.y + mouse.y - moveStart.mouse.y).rounded()
        )
        // ⌘ held: free placement
        if snapsToEdges, !event.modifierFlags.contains(.command), let visible = panel.cardScreen?.visibleFrame {
            let card = panel.cardFrame.offsetBy(dx: origin.x - panel.frame.minX, dy: origin.y - panel.frame.minY)
            let offset = ShelfPlacement.snapOffset(card: card, in: visible)
            origin.x += offset.x
            origin.y += offset.y
        }
        panel.setFrameOrigin(origin)
    }

    override func mouseUp(with event: NSEvent) {
        guard let start = moveStart else { return }
        moveStart = nil
        NSCursor.pop()
        let mouse = NSEvent.mouseLocation
        guard hypot(mouse.x - start.mouse.x, mouse.y - start.mouse.y) > 4 else { return }
        if let edge = ShelfPlacement.dockEdge(mouse: mouse, screens: NSScreen.screens.map(\.frame)) {
            onDroppedAtEdge?(edge)
        }
    }

    /// The pile cross-fades quickly into the tiles, which then fly from the pile to their own spot.
    func applyContinuousGeometry(detailProgress p: CGFloat, cardWidth: CGFloat) {
        // Before the guard: a shelf emptied from its open view must get its close button back
        detailProgress = p
        placeCloseButton()
        guard !shelf.isEmpty else { return }

        // A fully faded view must be hidden: alpha 0 alone would still catch clicks
        stackContainer.alphaValue = max(0, 1.0 - p * 4.0)
        stackContainer.isHidden = stackContainer.alphaValue <= 0.01
        detailContainer.alphaValue = min(1, p * 4.0)
        detailContainer.isHidden = p <= 0.01

        let headerAlpha = max(0, (p - 0.5) / 0.5)
        backToStackButton.alphaValue = headerAlpha
        detailCountLabel.alphaValue = headerAlpha
        layoutButton.alphaValue = headerAlpha

        let pile = CGPoint(x: (cardWidth - Tokens.Layout.detailPadding * 2 - detailLayout.tileSize.width) / 2, y: 0)
        for (idx, tile) in tiles.enumerated() {
            let spot = detailLayout.tileOrigin(at: idx)
            tile.setFrameOrigin(NSPoint(
                x: pile.x + (spot.x - pile.x) * p,
                y: pile.y + (spot.y - pile.y) * p
            ))
        }
    }

    /// At the end of the pocket's line, it slides onto the header line of the open view.
    private func placeCloseButton() {
        typealias Layout = Tokens.Layout
        let side = Layout.closeButtonHitSize, p = detailProgress
        let headerX = Layout.detailPadding + Layout.closeButtonSize / 2, headerY = Layout.detailPadding + Layout.detailHeaderHeight / 2
        let x = Layout.pocketButtonInset + (headerX - Layout.pocketButtonInset) * p
        let y = Layout.pocketFrontHeight / 2 + (headerY - Layout.pocketFrontHeight / 2) * p
        integratedCloseButton.frame = NSRect(x: bounds.width - x - side / 2, y: bounds.height - y - side / 2, width: side, height: side)
    }

    func finalizeDetailVisibility(isDetailExpanded: Bool) {
        guard !shelf.isEmpty else { return }
        stackContainer.isHidden = isDetailExpanded
        detailContainer.isHidden = !isDetailExpanded
        stackContainer.alphaValue = isDetailExpanded ? 0 : 1
        detailContainer.alphaValue = isDetailExpanded ? 1 : 0
        if !isDetailExpanded, !tiles.isEmpty {
            clearDetailTiles()
            tilesDirty = true
        }
        window?.invalidateCursorRects(for: self)
    }

    @objc private func handleDetailScroll() {
        HoverFocus.recheck()
    }

    @objc private func handleAccessibilityChange() {
        applyAppearance()
    }

    private func applyAppearance() {
        applyGlass(color: shelf.color, isLit: isDragHighlighted)
        onGlassChanged?(shelf.color, isDragHighlighted)
        integratedCloseButton.alphaValue = isCardHovered ? 1.0 : 0.7
        updateLabels()
    }

    private func buildHierarchy() {
        stackContainer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stackContainer)

        countLabel.font = Tokens.Typography.textCount
        countLabel.textColor = Tokens.Color.inkPrimary
        countLabel.alignment = .left
        countLabel.lineBreakMode = .byTruncatingMiddle
        countLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        stackContainer.addSubview(countLabel)

        sizeLabel.font = Tokens.Typography.textMeta
        sizeLabel.textColor = Tokens.Color.inkSecondary
        sizeLabel.alignment = .left
        sizeLabel.lineBreakMode = .byTruncatingTail
        sizeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        sizeLabel.translatesAutoresizingMaskIntoConstraints = false
        stackContainer.addSubview(sizeLabel)

        lipActionButton.translatesAutoresizingMaskIntoConstraints = false
        lipActionButton.setActiveHighlight(true)
        lipActionButton.onAction = { [weak self] in self?.onToggleQuickActions?() }
        stackContainer.addSubview(lipActionButton)

        detailContainer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(detailContainer)

        backToStackButton.target = self
        backToStackButton.action = #selector(handleBackToStack)
        backToStackButton.translatesAutoresizingMaskIntoConstraints = false
        detailContainer.addSubview(backToStackButton)

        detailCountLabel.font = Tokens.Typography.textMeta
        detailCountLabel.textColor = Tokens.Color.inkSecondary
        detailCountLabel.alignment = .right
        detailCountLabel.translatesAutoresizingMaskIntoConstraints = false
        detailCountLabel.lineBreakMode = .byTruncatingTail
        detailCountLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailContainer.addSubview(detailCountLabel)

        layoutButton.translatesAutoresizingMaskIntoConstraints = false
        layoutButton.onAction = { [weak self] in self?.onToggleList?() }
        detailContainer.addSubview(layoutButton)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.scrollerStyle = .overlay
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.documentView = gridContainer
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDetailScroll),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )
        detailContainer.addSubview(scrollView)

        integratedCloseButton.setSubtleBackdrop(true)
        integratedCloseButton.onAction = { [weak self] in self?.onCloseRequested?() }
        addSubview(integratedCloseButton)

        let pad = Tokens.Layout.pocketLabelInset
        let detailPad = Tokens.Layout.detailPadding
        let labels = NSLayoutGuide()
        stackContainer.addLayoutGuide(labels)
        let labelsEnd = labels.trailingAnchor.constraint(equalTo: stackContainer.trailingAnchor)
        self.labelsEnd = labelsEnd

        NSLayoutConstraint.activate([
            stackContainer.topAnchor.constraint(equalTo: topAnchor),
            stackContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            stackContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            stackContainer.bottomAnchor.constraint(equalTo: bottomAnchor),

            countLabel.bottomAnchor.constraint(equalTo: stackContainer.centerYAnchor),
            countLabel.leadingAnchor.constraint(equalTo: stackContainer.leadingAnchor, constant: pad),
            labels.leadingAnchor.constraint(equalTo: countLabel.leadingAnchor),
            countLabel.trailingAnchor.constraint(lessThanOrEqualTo: labels.trailingAnchor),
            labelsEnd,

            sizeLabel.topAnchor.constraint(equalTo: stackContainer.centerYAnchor, constant: 2),
            sizeLabel.leadingAnchor.constraint(equalTo: countLabel.leadingAnchor),
            sizeLabel.trailingAnchor.constraint(lessThanOrEqualTo: labels.trailingAnchor),

            lipActionButton.centerXAnchor.constraint(
                equalTo: stackContainer.trailingAnchor, constant: -Tokens.Layout.pocketButtonInset - Tokens.Layout.closeButtonHitSize
            ),
            lipActionButton.centerYAnchor.constraint(equalTo: stackContainer.centerYAnchor),
            lipActionButton.widthAnchor.constraint(equalToConstant: Tokens.Layout.closeButtonHitSize),
            lipActionButton.heightAnchor.constraint(equalToConstant: Tokens.Layout.closeButtonHitSize),

            detailContainer.topAnchor.constraint(equalTo: topAnchor, constant: detailPad),
            detailContainer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: detailPad),
            detailContainer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -detailPad),
            detailContainer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -detailPad),

            backToStackButton.topAnchor.constraint(equalTo: detailContainer.topAnchor),
            backToStackButton.leadingAnchor.constraint(equalTo: detailContainer.leadingAnchor),
            backToStackButton.heightAnchor.constraint(equalToConstant: Tokens.Layout.detailHeaderHeight),

            detailCountLabel.centerYAnchor.constraint(equalTo: backToStackButton.centerYAnchor),
            detailCountLabel.leadingAnchor.constraint(greaterThanOrEqualTo: backToStackButton.trailingAnchor, constant: 4),
            detailCountLabel.trailingAnchor.constraint(equalTo: layoutButton.leadingAnchor, constant: -4),

            // Leaves the corner to the close button
            layoutButton.trailingAnchor.constraint(equalTo: detailContainer.trailingAnchor, constant: -(Tokens.Layout.closeButtonSize + 4)),
            layoutButton.centerYAnchor.constraint(equalTo: backToStackButton.centerYAnchor),
            layoutButton.widthAnchor.constraint(equalToConstant: Tokens.Layout.detailHeaderHeight),
            layoutButton.heightAnchor.constraint(equalToConstant: Tokens.Layout.detailHeaderHeight),

            scrollView.topAnchor.constraint(equalTo: backToStackButton.bottomAnchor, constant: Tokens.Layout.detailHeaderGap),
            scrollView.leadingAnchor.constraint(equalTo: detailContainer.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: detailContainer.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: detailContainer.bottomAnchor)
        ])
    }

    func prepareForDetailTransition(with newShelf: Shelf, isDetailExpanded: Bool, selectedIndex: Int) {
        self.shelf = newShelf
        self.isDetailExpanded = isDetailExpanded
        self.selectedIndex = selectedIndex
        updateLabels()
        if isDetailExpanded, !shelf.isEmpty, tilesDirty || tiles.isEmpty {
            rebuildDetailTiles()
        }
        stackContainer.isHidden = false
        detailContainer.isHidden = false
    }

    func update(with newShelf: Shelf, isDetailExpanded: Bool, selectedIndex: Int) {
        let colorChanged = newShelf.color != shelf.color
        self.shelf = newShelf
        if colorChanged { applyAppearance() }
        selection.formIntersection(newShelf.items.map(\.id))
        self.isDetailExpanded = isDetailExpanded
        self.selectedIndex = selectedIndex

        let isEmpty = shelf.isEmpty
        stackContainer.isHidden = isDetailExpanded
        stackContainer.alphaValue = isDetailExpanded ? 0 : 1
        detailContainer.isHidden = isEmpty || !isDetailExpanded
        detailContainer.alphaValue = (isEmpty || !isDetailExpanded) ? 0 : 1

        populateContent()
    }

    private func populateContent() {
        updateLabels()
        guard !shelf.isEmpty else {
            clearDetailTiles()
            tilesDirty = false
            return
        }
        // Build detail tiles lazily: adding hundreds of files to a closed pocket creates zero tile views.
        guard isDetailExpanded else {
            tilesDirty = true
            return
        }
        rebuildDetailTiles()
    }

    private func clearDetailTiles() {
        tiles.forEach { $0.removeFromSuperview() }
        tiles.removeAll()
        HoverFocus.clear()
    }

    private func updateLabels() {
        lipActionButton.isHidden = shelf.isEmpty
        // The name stops before the buttons, whether there are one or two of them
        labelsEnd?.constant = -(Tokens.Layout.pocketButtonInset + Tokens.Layout.closeButtonHitSize * (shelf.isEmpty ? 0.5 : 1.5))
        guard !shelf.isEmpty else {
            countLabel.stringValue = emptyHint ?? (isDragHighlighted ? "Relâche ici" : "Déposer ici")
            sizeLabel.stringValue = message ?? (emptyHint == nil ? "Glisse, ça tombe dedans" : "Relâche pour lancer")
            sizeLabel.textColor = message == nil ? Tokens.Color.inkSecondary : Tokens.Color.accentActive
            return
        }
        countLabel.stringValue = shelf.shortTitle
        // Two columns only: the arrow alone leaves room for the count and the close button
        backToStackButton.title = ShelfDetailLayout(count: shelf.items.count, list: showsList).cardSize.width < 200 ? "" : " Pile"

        var pileLine = shelf.totalBytes > 0
            ? shelf.formattedSize
            : (shelf.items.count == 1 ? shelf.items[0].fileExtensionLabel : shelf.formattedCount)
        if shelf.customName == nil, shelf.items.count == 1, shelf.totalBytes > 0, !shelf.items[0].isImageFile {
            pileLine = "\(shelf.items[0].fileExtensionLabel) · \(pileLine)"
        }
        var detailLine = shelf.totalBytes > 0 ? "\(shelf.items.count) · \(shelf.formattedSize)" : shelf.formattedCount
        // Moving is the exception: it must be visible before anything leaves the shelf
        if movesOnDragOut {
            pileLine += " · déplacement"
            detailLine = "Déplacement"
        }
        sizeLabel.stringValue = message ?? pileLine
        detailCountLabel.stringValue = message ?? detailLine
        let color = message != nil || movesOnDragOut ? Tokens.Color.accentActive : Tokens.Color.inkSecondary
        sizeLabel.textColor = color
        detailCountLabel.textColor = color
    }

    // MARK: - Selection

    func selectAll() {
        selection = Set(shelf.items.map(\.id))
        refreshSelection()
    }

    /// Plain click selects one tile, ⌘ adds or removes it, ⇧ extends from the last one.
    private func select(_ index: Int, flags: NSEvent.ModifierFlags) {
        let id = shelf.items[index].id
        if flags.contains(.command) {
            if selection.isEmpty, shelf.items.indices.contains(selectedIndex) { selection.insert(shelf.items[selectedIndex].id) }
            if selection.contains(id), selection.count > 1 { selection.remove(id) } else { selection.insert(id) }
        } else if flags.contains(.shift) {
            let range = min(index, selectedIndex)...max(index, selectedIndex)
            selection = Set(shelf.items[range].map(\.id))
            refreshSelection()
            return
        } else if !(selection.count > 1 && selection.contains(id)) {
            selection = [id]
        }
        selectedIndex = index
        onSelectIndex?(index)
        refreshSelection()
    }

    private func refreshSelection() {
        let chosen = Set(selectedItems.map(\.id))
        for tile in tiles { tile.setSelected(chosen.contains(tile.item.id)) }
    }

    func updateSelection(_ newIndex: Int) {
        selectedIndex = newIndex
        selection = shelf.items.indices.contains(newIndex) ? [shelf.items[newIndex].id] : []
        refreshSelection()
        if tiles.indices.contains(selectedIndex) {
            tiles[selectedIndex].scrollToVisible(tiles[selectedIndex].bounds)
        }
    }

    private func rebuildDetailTiles() {
        clearDetailTiles()
        tilesDirty = false

        detailLayout = ShelfDetailLayout(count: shelf.items.count, list: showsList)
        let chosen = Set(selectedItems.map(\.id))
        gridContainer.frame = NSRect(origin: .zero, size: detailLayout.contentSize)
        scrollView.hasVerticalScroller = detailLayout.needsScrolling
        scrollView.verticalScrollElasticity = detailLayout.needsScrolling ? .automatic : .none

        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0

        for (idx, item) in shelf.items.enumerated() {
            let tileFrame = NSRect(origin: detailLayout.tileOrigin(at: idx), size: detailLayout.tileSize)
            let tile = ShelfDetailTileView(
                frame: tileFrame, item: item, isSelected: chosen.contains(item.id), isList: detailLayout.isList, scale: scale
            )
            tile.onSelect = { [weak self] flags in self?.select(idx, flags: flags) }
            tile.onClickWithoutDrag = { [weak self] flags in
                guard let self, flags.isDisjoint(with: [.command, .shift]) else { return }
                self.selection = [item.id]
                self.refreshSelection()
            }
            tile.onOpen = { [weak self] in self?.onOpenIndex?(idx) }
            tile.onBeginDrag = { [weak self] event in
                guard let self else { return }
                self.beginDragging(self.selectedItems, with: event)
            }
            tile.menuProvider = { [weak self] in
                guard let self else { return nil }
                if !self.selection.contains(item.id) { self.select(idx, flags: []) }
                return self.menuProvider?(self.selectedItems)
            }
            // First item on top, like in the pile the tiles fly out from
            gridContainer.addSubview(tile, positioned: .below, relativeTo: nil)
            tiles.append(tile)
        }
    }

    // MARK: - Drag Out (copies, unless the user ticked "Déplacer")

    func beginDraggingAll(with event: NSEvent) { beginDragging(shelf.items, with: event) }

    private func beginDragging(_ items: [ShelfItem], with event: NSEvent) {
        guard !items.isEmpty else { return }
        draggedItems = items

        let draggingItems: [NSDraggingItem] = items.enumerated().map { index, item in
            let dragItem = NSDraggingItem(pasteboardWriter: item.makePasteboardWriter(inBatch: items.count > 1))
            let offset = CGFloat(min(index, 4)) * 3.0
            let iconSize = CGSize(width: 48, height: 48)
            let localPoint = convert(event.locationInWindow, from: nil)
            let frame = NSRect(
                x: localPoint.x - 24 + offset,
                y: localPoint.y - 24 - offset,
                width: iconSize.width,
                height: iconSize.height
            )
            let dragImage: NSImage
            if let fileURL = item.fileURL {
                dragImage = NSWorkspace.shared.icon(forFile: fileURL.path)
            } else {
                dragImage = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil) ?? NSImage()
            }
            dragImage.size = iconSize
            dragItem.setDraggingFrame(frame, contents: dragImage)
            return dragItem
        }

        beginDraggingSession(with: draggingItems, event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        movesOnDragOut && context == .outsideApplication ? [.move, .copy, .generic] : .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        let items = draggedItems
        draggedItems = []
        guard !operation.isEmpty, !items.isEmpty else { return }
        onDragOutEnded?(items, operation)
    }

    func isOwnDragSource(_ sender: any NSDraggingInfo) -> Bool {
        (sender.draggingSource as AnyObject?) === self
    }

    func setExternalDragHighlighted(_ highlighted: Bool) {
        guard isDragHighlighted != highlighted else { return }
        isDragHighlighted = highlighted
        applyAppearance()
    }

    func acceptDroppedPasteboard(_ pasteboard: NSPasteboard) -> Bool {
        return PasteboardIngester.receive(from: pasteboard) {
            message = "Réception…"
        } completion: { [weak self] items in
            self?.message = nil
            if items.isEmpty { NSSound.beep() } else { self?.onDropItems?(items) }
        }
    }

    private func isOwnDrag(_ sender: any NSDraggingInfo) -> Bool {
        isOwnDragSource(sender)
    }

    // MARK: - NSDraggingDestination

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard !isOwnDrag(sender) else { return [] }
        isDragHighlighted = true
        applyAppearance()
        onDragHoverChanged?(true)
        return .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        isDragHighlighted = false
        applyAppearance()
        onDragHoverChanged?(false)
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        isDragHighlighted = false
        applyAppearance()
        onDragHoverChanged?(false)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        isDragHighlighted = false
        applyAppearance()
        onDragHoverChanged?(false)
        guard !isOwnDrag(sender) else { return false }
        return acceptDroppedPasteboard(sender.draggingPasteboard)
    }

    // MARK: - Context Menu

    override func menu(for event: NSEvent) -> NSMenu? {
        menuProvider?(isDetailExpanded && selection.count > 1 ? selectedItems : shelf.items)
    }

    @objc private func handleBackToStack() { onToggleDetail?(false) }
}
