import AppKit
import Carbon.HIToolbox

/// Keycap badge that records a new shortcut when clicked. Esc cancels, Delete removes the shortcut.
@MainActor
final class ShortcutRecorderView: NSView {
    private let label = NSTextField(labelWithString: "")
    private let title: String
    private var isHovered = false
    private var trackingArea: NSTrackingArea?
    private(set) var isRecording = false

    var combo: KeyCombo? { didSet { refresh() } }

    /// Asked for every new combo: returns `false` to refuse it and keep recording.
    var onCapture: ((KeyCombo?) -> Bool)?
    var onRecordingChanged: ((Bool) -> Void)?

    init(title: String) {
        self.title = title
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1.0

        label.font = Tokens.Typography.rounded(ofSize: 11, weight: .semibold, tabular: true)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9)
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    // MARK: - Recording

    func beginRecording() {
        guard !isRecording else { return }
        window?.makeFirstResponder(self)
        isRecording = true
        onRecordingChanged?(true)
        refresh()
    }

    func endRecording() {
        guard isRecording else { return }
        isRecording = false
        onRecordingChanged?(false)
        refresh()
    }

    private func capture(_ event: NSEvent) {
        let new = KeyCombo(event: event)
        if new.modifiers == 0 {
            if Int(new.keyCode) == kVK_Escape { endRecording(); return }
            if [kVK_Delete, kVK_ForwardDelete].contains(Int(new.keyCode)) {
                if onCapture?(nil) == true { combo = nil; endRecording() }
                return
            }
        }
        if onCapture?(new) == true {
            combo = new
            endRecording()
        } else {
            NSSound.beep()
        }
    }

    // MARK: - Events

    override var acceptsFirstResponder: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func mouseDown(with event: NSEvent) {
        isRecording ? endRecording() : beginRecording()
    }

    override func accessibilityPerformPress() -> Bool {
        beginRecording()
        return true
    }

    override func resignFirstResponder() -> Bool {
        endRecording()
        return super.resignFirstResponder()
    }

    override func keyDown(with event: NSEvent) {
        if isRecording {
            capture(event)
        } else if [kVK_Space, kVK_Return].contains(Int(event.keyCode)) {
            beginRecording()
        } else {
            super.keyDown(with: event)
        }
    }

    // ⌘ and ⌃ combos arrive here before `keyDown`
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isRecording, event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        capture(event)
        return true
    }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
    }

    override var focusRingMaskBounds: NSRect { bounds }

    // MARK: - Look

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true; applyColors() }
    override func mouseExited(with event: NSEvent) { isHovered = false; applyColors() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func refresh() {
        label.stringValue = isRecording ? "Tape ton raccourci…" : (combo?.displayString ?? "Aucun")
        toolTip = isRecording ? "Échap pour annuler · ⌫ pour enlever" : "Clique pour changer"
        setAccessibilityValue(label.stringValue)
        applyColors()
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isRecording {
                label.textColor = Tokens.Color.accentActive
                layer?.backgroundColor = Tokens.Color.accentActiveSurface.cgColor
                layer?.borderColor = Tokens.Color.accentActive.cgColor
            } else if combo != nil {
                label.textColor = Tokens.Color.accentActive
                layer?.backgroundColor = Tokens.Color.accentActiveSurface.cgColor
                layer?.borderColor = isHovered
                    ? Tokens.Color.accentActive.withAlphaComponent(0.55).cgColor
                    : NSColor.clear.cgColor
            } else {
                label.textColor = Tokens.Color.inkSecondary
                layer?.backgroundColor = Tokens.Color.iconButtonHover.cgColor
                layer?.borderColor = isHovered ? Tokens.Color.inkSecondary.cgColor : Tokens.Color.borderTile.cgColor
            }
        }
    }
}
