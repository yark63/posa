import AppKit
import Foundation

/// Opt-in mouse-shake monitor during active file/content drags. Requires ZERO macOS permissions.
///
/// macOS modal drag sessions (`CoreDrag`) do not reliably forward `leftMouseDragged` to global monitors,
/// and a `CGEventTap` stays disabled without a permission. So only `leftMouseDown` is observed, then the
/// public pointer position is sampled until the button is released.
///
/// Resource hygiene:
/// - Nothing is installed unless the user enables the trigger.
/// - The sampling timer exists ONLY while the left button is held (0% idle CPU).
/// - Verifies `NSPasteboard(name: .drag).changeCount` changed since mouse-down so painting/sliders never false-trigger.
@MainActor
public final class MouseShakeMonitor {
    private static let sampleInterval: TimeInterval = 1.0 / 60.0

    private var detector = ShakeDetector()
    private var globalMonitor: Any?
    private var sampleTimer: Timer?
    private var dragStartPasteboardCount = 0
    private var shakeEnabled = false
    private var modifier: NSEvent.ModifierFlags?
    private var ignoredApps = Set<String>()
    /// The key must be pressed during the drag: holding ⇧ while selecting files is not a request.
    private var modifierWasReleased = false
    private var modifierSamples = 0
    private static let modifierHoldSamples = 9 // 150 ms

    public var onShakeDetected: ((NSPoint) -> Void)?

    public init() {}

    public func configure(
        shakeEnabled: Bool,
        sensitivity: PreferencesStore.ShakeSensitivity,
        modifier: DragModifier = .off,
        ignoredApps: [String] = []
    ) {
        self.shakeEnabled = shakeEnabled
        self.ignoredApps = Set(ignoredApps)
        switch modifier {
        case .off: self.modifier = nil
        case .shift: self.modifier = .shift
        case .control: self.modifier = .control
        case .command: self.modifier = .command
        }
        detector.configuration.minReversals = sensitivity.minReversals
        detector.configuration.minExcursionPoints = sensitivity.minExcursionPoints

        if shakeEnabled || self.modifier != nil {
            start()
        } else {
            stop()
        }
    }

    public func stop() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
        }
        globalMonitor = nil
        endSampling()
    }

    private func start() {
        guard globalMonitor == nil else { return }

        // Global monitors never report Posa's own windows: dragging an item OUT of a shelf
        // must not make that shelf jump under the cursor and cover the drop target.
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            MainActor.assumeIsolated { self?.beginSampling() }
        }
    }

    // MARK: - Pointer sampling (runs ONLY while the left button is held)

    private func beginSampling() {
        endSampling()
        if let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier, ignoredApps.contains(app) { return }
        modifierWasReleased = false
        modifierSamples = 0
        dragStartPasteboardCount = NSPasteboard(name: .drag).changeCount

        let timer = Timer(timeInterval: Self.sampleInterval, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            MainActor.assumeIsolated { self.sample() }
        }
        // `.common` keeps sampling alive inside AppKit's own drag tracking loop
        RunLoop.main.add(timer, forMode: .common)
        sampleTimer = timer
    }

    private func endSampling() {
        sampleTimer?.invalidate()
        sampleTimer = nil
        detector.resetGesture()
    }

    private func sample() {
        guard NSEvent.pressedMouseButtons & 1 == 1 else {
            endSampling()
            return
        }
        // Only evaluate shake when macOS actually initiated a drag-and-drop payload
        guard NSPasteboard(name: .drag).changeCount != dragStartPasteboardCount else { return }

        let location = NSEvent.mouseLocation
        if let modifier {
            if NSEvent.modifierFlags.contains(modifier) {
                modifierSamples += modifierWasReleased ? 1 : 0
            } else {
                modifierWasReleased = true
                modifierSamples = 0
            }
            if modifierSamples == Self.modifierHoldSamples { onShakeDetected?(location) }
        }
        if shakeEnabled, detector.feed(point: location, timestamp: ProcessInfo.processInfo.systemUptime) {
            onShakeDetected?(location)
        }
    }
}
