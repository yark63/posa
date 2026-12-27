import AppKit

/// Shared non-activating Liquid Glass popover panel (`ShelfActionPalettePanel` and `StatusBarPopoverPanel`).
/// Centralizes window configuration, fade-in presentation, outside-click & Escape dismissal, and monitor cleanup on `deinit`.
@MainActor
class GlassPopoverPanel: NSPanel {
    private final class MonitorBox: @unchecked Sendable {
        var global: Any?
        var local: Any?

        func removeAll() {
            if let global { NSEvent.removeMonitor(global) }
            if let local { NSEvent.removeMonitor(local) }
            global = nil
            local = nil
        }
    }

    private let monitors = MonitorBox()
    private var onDismiss: (() -> Void)?
    /// On screen, the button that opened this menu. A click there is left to the button, which closes the menu:
    /// closing it here first would make the same click open it again.
    var openerRect: NSRect?
    var hasActiveMonitors: Bool { monitors.global != nil || monitors.local != nil }

    init(contentRect: NSRect, level: NSWindow.Level, onDismiss: @escaping () -> Void) {
        self.onDismiss = onDismiss
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        self.level = level
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
    }

    deinit {
        let box = monitors
        if Thread.isMainThread {
            box.removeAll()
        } else {
            DispatchQueue.main.async { box.removeAll() }
        }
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
        monitors.removeAll()
        orderOut(nil)
        let cb = onDismiss
        onDismiss = nil
        cb?()
    }

    /// Subclasses can override Escape (e.g. popping a nested page before dismissing).
    func handleEscape() {
        dismiss()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { handleEscape(); return }
        super.keyDown(with: event)
    }

    func clickedOutside(at point: NSPoint) {
        if let openerRect, NSMouseInRect(point, openerRect, false) { return }
        dismiss()
    }

    func installDismissMonitors() {
        monitors.removeAll()
        monitors.global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.clickedOutside(at: NSEvent.mouseLocation) }
        }
        monitors.local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown, event.keyCode == 53 {
                self.handleEscape()
                return nil
            }
            if (event.type == .leftMouseDown || event.type == .rightMouseDown), event.window !== self {
                self.clickedOutside(at: NSEvent.mouseLocation)
            }
            return event
        }
    }
}
