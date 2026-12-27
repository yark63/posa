import CoreGraphics
import Foundation

/// Pure, zero-allocation stateful mouse-shake detector.
/// Designed to run ONLY while a drag gesture is active (0% idle CPU) and resist false triggers
/// from normal pointer movement, painting, or dragging sliders.
public struct ShakeDetector: Sendable {
    public struct Configuration: Equatable, Sendable {
        public var minReversals: Int
        public var minExcursionPoints: CGFloat
        public var maxWindowDuration: TimeInterval
        public var cooldownDuration: TimeInterval

        public init(
            minReversals: Int = 3,
            minExcursionPoints: CGFloat = 36,
            maxWindowDuration: TimeInterval = 0.55,
            cooldownDuration: TimeInterval = 1.2
        ) {
            self.minReversals = max(2, minReversals)
            self.minExcursionPoints = max(12, minExcursionPoints)
            self.maxWindowDuration = max(0.2, maxWindowDuration)
            self.cooldownDuration = max(0.3, cooldownDuration)
        }
    }

    public var configuration: Configuration

    private var lastPoint: CGPoint?
    private var anchorX: CGFloat = 0
    private var currentDirectionX: Int = 0 // -1 left, +1 right, 0 none
    private var reversalTimestamps: [TimeInterval] = []
    private var lastTriggerTime: TimeInterval = -.infinity

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    /// Resets gesture state (call on `leftMouseDown` and `leftMouseUp`).
    public mutating func resetGesture() {
        lastPoint = nil
        anchorX = 0
        currentDirectionX = 0
        reversalTimestamps.removeAll(keepingCapacity: true)
    }

    /// Feeds a pointer location during an active drag.
    /// Returns `true` exactly once when a deliberate rapid back-and-forth shake is detected.
    @discardableResult
    public mutating func feed(point: CGPoint, timestamp: TimeInterval) -> Bool {
        if timestamp - lastTriggerTime < configuration.cooldownDuration {
            return false
        }

        guard let previous = lastPoint else {
            lastPoint = point
            anchorX = point.x
            return false
        }

        let dx = point.x - previous.x
        let dy = point.y - previous.y
        lastPoint = point

        // Ignore predominantly vertical motion (allow natural diagonal trackpad shakes)
        if abs(dx) < 1.5 || abs(dy) > abs(dx) * 2.4 {
            return false
        }

        let stepDir = dx > 0 ? 1 : -1

        if currentDirectionX == 0 {
            if abs(point.x - anchorX) >= configuration.minExcursionPoints {
                currentDirectionX = stepDir
                anchorX = point.x
            }
            return false
        }

        if stepDir == currentDirectionX {
            // Continuing in same direction: extend extreme anchor
            if (stepDir > 0 && point.x > anchorX) || (stepDir < 0 && point.x < anchorX) {
                anchorX = point.x
            }
            return false
        }

        // Opposite direction: count a reversal only once movement travels past `minExcursionPoints`
        let travelFromExtreme = abs(point.x - anchorX)
        guard travelFromExtreme >= configuration.minExcursionPoints else {
            return false
        }

        currentDirectionX = stepDir
        anchorX = point.x
        reversalTimestamps.append(timestamp)

        // Trim reversals outside the rolling time window
        let cutoff = timestamp - configuration.maxWindowDuration
        reversalTimestamps.removeAll { $0 < cutoff }

        if reversalTimestamps.count >= configuration.minReversals {
            lastTriggerTime = timestamp
            resetGesture()
            return true
        }

        return false
    }
}
