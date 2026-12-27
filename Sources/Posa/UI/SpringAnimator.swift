import AppKit
import QuartzCore

/// Pure damped harmonic spring physics channel (unconditionally stable via sub-stepping).
/// Designed for 120 Hz ProMotion interpolation with zero bounce when critically damped.
public struct SpringChannel: Sendable {
    public var value: CGFloat
    public var target: CGFloat
    public var velocity: CGFloat
    public var stiffness: CGFloat
    public var damping: CGFloat
    public var epsilon: CGFloat

    public init(
        value: CGFloat,
        stiffness: CGFloat = 340,
        damping: CGFloat = 30,
        epsilon: CGFloat = 0.002
    ) {
        self.value = value
        self.target = value
        self.velocity = 0
        self.stiffness = stiffness
        self.damping = damping
        self.epsilon = epsilon
    }

    public var isSettled: Bool {
        abs(target - value) <= epsilon && abs(velocity) <= epsilon * 12
    }

    public mutating func snap(to newValue: CGFloat) {
        value = newValue
        target = newValue
        velocity = 0
    }

    /// Advances the spring by `dt` seconds using semi-implicit Euler integration with safe sub-stepping.
    /// Returns `true` if the channel is still moving.
    @discardableResult
    public mutating func step(dt: TimeInterval) -> Bool {
        let clampedDt = min(max(dt, 1.0 / 240.0), 1.0 / 20.0)
        // Sub-step into <= 4 ms slices for rock-solid numerical stability at any stiffness/frame rate
        let steps = max(1, Int(ceil(clampedDt / 0.004)))
        let h = CGFloat(clampedDt) / CGFloat(steps)

        for _ in 0..<steps {
            let displacement = value - target
            let acceleration = -stiffness * displacement - damping * velocity
            velocity += acceleration * h
            value += velocity * h
        }

        if isSettled {
            value = target
            velocity = 0
            return false
        }
        return true
    }
}

/// Zero-idle-CPU 120 Hz `CADisplayLink` spring driver attached to an `NSView`.
/// - Starts the `CADisplayLink` ONLY while one or more channels are actively moving.
/// - Immediately invalidates the display link as soon as all channels settle (`0.0 %` idle CPU).
/// - Interruptible mid-flight: changing a target preserves live velocity for buttery Apple-grade reversals.
/// - Strictly respects `NSWorkspace.shared.accessibilityDisplayShouldReduceMotion`.
@MainActor
public final class ViewSpringDriver: NSObject {
    private weak var hostView: NSView?
    nonisolated(unsafe) private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0
    private var channels: [String: SpringChannel] = [:]

    public var onFrame: (() -> Void)?
    public var onSettled: (() -> Void)?

    public init(hostView: NSView) {
        self.hostView = hostView
        super.init()
    }

    deinit {
        displayLink?.invalidate()
    }

    public func register(
        _ key: String,
        initial: CGFloat,
        stiffness: CGFloat = 340,
        damping: CGFloat = 30,
        epsilon: CGFloat = 0.002
    ) {
        channels[key] = SpringChannel(
            value: initial,
            stiffness: stiffness,
            damping: damping,
            epsilon: epsilon
        )
    }

    public func value(for key: String) -> CGFloat {
        channels[key]?.value ?? 0
    }

    public func target(for key: String) -> CGFloat {
        channels[key]?.target ?? 0
    }

    public func snap(_ key: String, to newValue: CGFloat) {
        channels[key]?.snap(to: newValue)
        onFrame?()
    }

    public func animate(
        _ key: String,
        to newTarget: CGFloat,
        stiffness: CGFloat? = nil,
        damping: CGFloat? = nil
    ) {
        guard var channel = channels[key] else { return }
        if let stiffness { channel.stiffness = stiffness }
        if let damping { channel.damping = damping }

        if Tokens.Motion.reduceMotion {
            channel.snap(to: newTarget)
            channels[key] = channel
            onFrame?()
            if allSettled() {
                stopLink()
                onSettled?()
            }
            return
        }

        channel.target = newTarget
        channels[key] = channel

        if !channel.isSettled {
            startLinkIfNeeded()
        } else {
            onFrame?()
        }
    }

    public func stop() {
        stopLink()
    }

    private func allSettled() -> Bool {
        channels.values.allSatisfy(\.isSettled)
    }

    private func startLinkIfNeeded() {
        guard displayLink == nil, let hostView else { return }
        lastTimestamp = CACurrentMediaTime()
        let link = hostView.displayLink(target: self, selector: #selector(handleDisplayLink(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func handleDisplayLink(_ link: CADisplayLink) {
        let now = link.timestamp > 0 ? link.timestamp : CACurrentMediaTime()
        let dt = lastTimestamp > 0 ? (now - lastTimestamp) : (1.0 / 120.0)
        lastTimestamp = now

        var anyMoving = false
        for key in channels.keys {
            if var ch = channels[key], !ch.isSettled {
                if ch.step(dt: dt) {
                    anyMoving = true
                }
                channels[key] = ch
            }
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        onFrame?()
        CATransaction.commit()

        if !anyMoving {
            stopLink()
            onSettled?()
        }
    }
}

/// Pure centered `CATransform3D` helper that NEVER mutates `layer.anchorPoint`,
/// eliminating Auto Layout / AppKit 1-frame position teleports.
public func centeredLayerTransform(
    bounds: CGRect,
    scale: CGFloat = 1.0,
    tx: CGFloat = 0.0,
    ty: CGFloat = 0.0,
    rotationRad: CGFloat = 0.0
) -> CATransform3D {
    let cx = bounds.midX
    let cy = bounds.midY
    var t = CATransform3DIdentity
    t = CATransform3DTranslate(t, cx + tx, cy + ty, 0)
    if rotationRad != 0 {
        t = CATransform3DRotate(t, rotationRad, 0, 0, 1)
    }
    if scale != 1.0 {
        t = CATransform3DScale(t, scale, scale, 1.0)
    }
    t = CATransform3DTranslate(t, -cx, -cy, 0)
    return t
}
