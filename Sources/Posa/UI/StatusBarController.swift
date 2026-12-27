import AppKit
import Foundation

/// Single monochrome template icon in the macOS menu bar that acts as both a direct drag-and-drop target
/// and the trigger for Posa's Liquid Glass Control Center popover ("Le Galet").
@MainActor
public final class StatusBarController: NSObject {
    private let statusItem: NSStatusItem
    private let dropOverlayView: StatusBarDropView
    private let updateBadge = UpdateBadge()
    private var icon = MenuBarIcon.posa
    private var popoverPanel: StatusBarPopoverPanel?

    public var onNewFloatingShelf: (() -> Void)?
    public var onClipboardToShelf: (() -> Void)?
    public var onReopenLastShelf: (() -> Void)?
    public var onOpenPreferences: (() -> Void)?
    public var onQuit: (() -> Void)?
    public var onInstallUpdate: (() -> Void)?
    public var pendingUpdateProvider: (() -> String?)?
    public var onDropItems: (([ShelfItem], NSPoint) -> Void)?
    public var shortcutProvider: ((GlobalHotKeyManager.Action) -> KeyCombo?)?
    public var recentShelvesProvider: (() -> [Shelf])?
    public var activeShelfCountProvider: (() -> Int)?
    public var onReopenRecentShelf: ((UUID) -> Void)?
    public var onClearRecentShelves: (() -> Void)?
    public var onClearPinnedShelves: (() -> Void)?
    public var onOpenGuide: (() -> Void)?
    public var onForgetRecentShelf: ((UUID) -> Void)?
    public var canUndoProvider: (() -> Bool)?

    private lazy var badgeX = statusItem.button.map { updateBadge.centerXAnchor.constraint(equalTo: $0.centerXAnchor) }
    private lazy var badgeY = statusItem.button.map { updateBadge.centerYAnchor.constraint(equalTo: $0.centerYAnchor) }

    public override init() {
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        self.dropOverlayView = StatusBarDropView(frame: .zero)
        super.init()
        configureButton()
    }

    private func configureButton() {
        guard let button = statusItem.button else { return }

        button.addSubview(updateBadge)
        NSLayoutConstraint.activate([badgeX, badgeY].compactMap { $0 })
        refresh()
        button.target = self
        button.action = #selector(togglePopover)
        button.sendAction(on: [.leftMouseDown, .rightMouseDown])

        dropOverlayView.frame = button.bounds
        dropOverlayView.autoresizingMask = [.width, .height]
        dropOverlayView.onHighlightChanged = { [weak button] highlighted in
            button?.highlight(highlighted)
        }
        dropOverlayView.onDropItems = { [weak self, weak button] items in
            guard let self else { return }
            self.closePopover()
            let screenPoint: NSPoint
            if let button, let window = button.window {
                let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
                screenPoint = NSPoint(x: rect.midX, y: rect.minY - 8)
            } else {
                screenPoint = NSEvent.mouseLocation
            }
            self.onDropItems?(items, screenPoint)
        }
        button.addSubview(dropOverlayView)
    }

    public func setIcon(_ icon: MenuBarIcon) {
        self.icon = icon
        refresh()
    }

    /// Draws the icon again, with its red dot when a version is waiting.
    public func refresh() {
        guard let button = statusItem.button else { return }
        let pending = pendingUpdateProvider?()
        let plain = Self.image(for: icon)
        button.image = pending == nil ? plain : plain.map(UpdateBadge.makeRoom(in:))
        button.toolTip = pending.map { "Posa \($0) est disponible" } ?? "Posa : glisse des fichiers ici ou clique pour ouvrir"
        updateBadge.isHidden = pending == nil
        if let size = plain?.size {
            let center = UpdateBadge.center(on: size)
            badgeX?.constant = center.x - size.width / 2
            badgeY?.constant = size.height / 2 - center.y
        }
    }

    static func image(for icon: MenuBarIcon) -> NSImage? {
        guard icon != .posa else { return PosaMark.menuBarImage() }
        let image = NSImage(systemSymbolName: icon.rawValue, accessibilityDescription: "Posa")?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        image?.isTemplate = true
        return image
    }

    public func closePopover() {
        popoverPanel?.dismiss()
        popoverPanel = nil
        statusItem.button?.highlight(false)
    }

    /// Creates a previewable popover content view (used by visual snapshot checks).
    func makePopoverRootView() -> NSView {
        StatusBarPopoverRootView(
            canUndo: canUndoProvider?() ?? false,
            pendingUpdate: pendingUpdateProvider?(),
            recentShelves: recentShelvesProvider?() ?? [],
            newShortcut: shortcutProvider?(.newFloatingShelf)?.displayString,
            clipShortcut: shortcutProvider?(.clipboardToShelf)?.displayString,
            undoShortcut: shortcutProvider?(.reopenLastShelf)?.displayString,
            callbacks: makeCallbacks(),
            dismiss: { [weak self] in self?.closePopover() }
        )
    }

    @objc private func togglePopover() {
        if popoverPanel != nil {
            closePopover()
            return
        }
        guard let button = statusItem.button, let window = button.window else { return }
        let anchorRect = window.convertToScreen(button.convert(button.bounds, to: nil))
        button.highlight(true)

        let panel = StatusBarPopoverPanel(
            anchorRect: anchorRect,
            canUndo: canUndoProvider?() ?? false,
            pendingUpdate: pendingUpdateProvider?(),
            recentShelves: recentShelvesProvider?() ?? [],
            newShortcut: shortcutProvider?(.newFloatingShelf)?.displayString,
            clipShortcut: shortcutProvider?(.clipboardToShelf)?.displayString,
            undoShortcut: shortcutProvider?(.reopenLastShelf)?.displayString,
            callbacks: makeCallbacks(),
            onDismiss: { [weak self] in
                self?.popoverPanel = nil
                self?.statusItem.button?.highlight(false)
                // The previews of the menu are not kept in memory while no shelf is open
                if self?.activeShelfCountProvider?() == 0 { ThumbnailLoader.shared.purgeCache() }
            }
        )
        popoverPanel = panel
        panel.present()
    }

    private func makeCallbacks() -> StatusBarPopoverPanel.Callbacks {
        StatusBarPopoverPanel.Callbacks(
            onNewShelf: { [weak self] in self?.onNewFloatingShelf?() },
            onClipboard: { [weak self] in self?.onClipboardToShelf?() },
            onReopenLast: { [weak self] in self?.onReopenLastShelf?() },
            onReopenRecent: { [weak self] id in self?.onReopenRecentShelf?(id) },
            onForgetRecent: { [weak self] id in self?.onForgetRecentShelf?(id) },
            onClearRecent: { [weak self] in self?.onClearRecentShelves?() },
            onClearPinned: { [weak self] in
                guard Dialogs.confirm(
                    "Effacer les étagères épinglées ?", detail: "Elles quittent la liste. Leurs fichiers ne sont pas touchés.", button: "Effacer"
                ) else { return }
                self?.onClearPinnedShelves?()
            },
            onOpenPreferences: { [weak self] in self?.onOpenPreferences?() },
            onOpenGuide: { [weak self] in self?.onOpenGuide?() },
            onInstallUpdate: { [weak self] in self?.onInstallUpdate?() },
            onQuit: { [weak self] in self?.onQuit?() }
        )
    }
}

// MARK: - Liquid Glass Top Menu Bar Popover

@MainActor
final class StatusBarPopoverPanel: NSPanel {
    struct Callbacks {
        var onNewShelf: () -> Void
        var onClipboard: () -> Void
        var onReopenLast: () -> Void
        var onReopenRecent: (UUID) -> Void
        var onForgetRecent: (UUID) -> Void
        var onClearRecent: () -> Void
        var onClearPinned: () -> Void
        var onOpenPreferences: () -> Void
        var onOpenGuide: () -> Void
        var onInstallUpdate: () -> Void
        var onQuit: () -> Void
    }

    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var onDismiss: (() -> Void)?

    init(
        anchorRect: NSRect,
        canUndo: Bool,
        pendingUpdate: String?,
        recentShelves: [Shelf],
        newShortcut: String?,
        clipShortcut: String?,
        undoShortcut: String?,
        callbacks: Callbacks,
        onDismiss: @escaping () -> Void
    ) {
        self.onDismiss = onDismiss
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: Tokens.Layout.menuWidth, height: 320),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false

        let root = StatusBarPopoverRootView(
            canUndo: canUndo,
            pendingUpdate: pendingUpdate,
            recentShelves: recentShelves,
            newShortcut: newShortcut,
            clipShortcut: clipShortcut,
            undoShortcut: undoShortcut,
            callbacks: callbacks,
            dismiss: { [weak self] in self?.dismiss() }
        )
        let height = root.fittedHeight
        root.frame = NSRect(x: 0, y: 0, width: Tokens.Layout.menuWidth, height: height)
        contentView = root

        position(below: anchorRect, size: NSSize(width: Tokens.Layout.menuWidth, height: height))
        installMonitors()
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func present() {
        alphaValue = 0
        orderFrontRegardless()
        if Tokens.Motion.reduceMotion {
            alphaValue = 1
            return
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            ctx.timingFunction = Tokens.Motion.timingFunction()
            animator().alphaValue = 1
        }
    }

    func dismiss() {
        removeMonitors()
        orderOut(nil)
        let cb = onDismiss
        onDismiss = nil
        cb?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { dismiss(); return }
        super.keyDown(with: event)
    }

    private func position(below anchor: NSRect, size: NSSize) {
        let screen = NSScreen.screens.first { NSMouseInRect(NSPoint(x: anchor.midX, y: anchor.midY), $0.frame, false) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let idealX = anchor.midX - size.width / 2
        let x = max(visible.minX + 8, min(idealX, visible.maxX - size.width - 8))
        let y = min(anchor.minY - 6, visible.maxY - 6) - size.height
        setFrame(NSRect(x: x.rounded(), y: max(visible.minY + 8, y.rounded()), width: size.width, height: size.height), display: false)
    }

    private func installMonitors() {
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown, event.keyCode == 53 {
                self.dismiss()
                return nil
            }
            if (event.type == .leftMouseDown || event.type == .rightMouseDown), event.window !== self {
                self.dismiss()
            }
            return event
        }
    }

    private func removeMonitors() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
    }
}

/// Transparent view overlaid on `NSStatusItem.button` to receive native macOS drags without blocking clicks.
@MainActor
private final class StatusBarDropView: NSView {
    var onHighlightChanged: ((Bool) -> Void)?
    var onDropItems: (([ShelfItem]) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes(PasteboardIngester.supportedPasteboardTypes)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Let normal left/right clicks pass directly through to NSStatusBarButton.
        nil
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        // A source inside the app is one of Posa's shelves: its files could come back to it, and close it as if they had left
        guard sender.draggingSource == nil else { return [] }
        onHighlightChanged?(true)
        return .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        onHighlightChanged?(false)
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        onHighlightChanged?(false)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        onHighlightChanged?(false)
        return PasteboardIngester.receive(from: sender.draggingPasteboard) { [weak self] items in
            if items.isEmpty { NSSound.beep() } else { self?.onDropItems?(items) }
        }
    }
}
