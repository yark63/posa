import CoreGraphics
import Foundation
import Testing
@testable import PosaCore

@Suite("ShakeDetector")
struct ShakeDetectorTests {

    @Test("Triggers on deliberate rapid horizontal shake")
    func detectsRapidShake() {
        var detector = ShakeDetector(configuration: .init(
            minReversals: 3,
            minExcursionPoints: 30,
            maxWindowDuration: 0.6,
            cooldownDuration: 1.0
        ))

        let points: [(CGFloat, TimeInterval)] = [
            (100, 0.00),
            (145, 0.05), // establishes +1 direction
            (100, 0.12), // reversal 1 (-1)
            (150, 0.20), // reversal 2 (+1)
            (100, 0.28)  // reversal 3 (-1) -> trigger!
        ]

        var triggered = false
        for (x, t) in points {
            if detector.feed(point: CGPoint(x: x, y: 200), timestamp: t) {
                triggered = true
            }
        }
        #expect(triggered)
    }

    @Test("Triggers when the pointer is sampled at 60 Hz, as MouseShakeMonitor does")
    func detectsShakeSampledAt60Hz() {
        var detector = ShakeDetector()
        var triggers = 0
        for step in 0..<60 {
            let t = Double(step) / 60
            // 4 back-and-forth per second, 120 pt wide
            let x = 500 + 60 * CGFloat(sin(2 * Double.pi * 4 * t))
            if detector.feed(point: CGPoint(x: x, y: 300), timestamp: t) {
                triggers += 1
            }
        }
        #expect(triggers == 1)
    }

    @Test("Does not trigger on straight drag across screen")
    func ignoresStraightDrag() {
        var detector = ShakeDetector()
        for step in 0..<40 {
            let x = CGFloat(step * 15)
            let triggered = detector.feed(point: CGPoint(x: x, y: 300), timestamp: Double(step) * 0.015)
            #expect(!triggered)
        }
    }

    @Test("Does not trigger on tiny jitter")
    func ignoresSmallJitter() {
        var detector = ShakeDetector()
        for step in 0..<20 {
            let x: CGFloat = (step % 2 == 0) ? 100 : 112 // 12pt < 36pt threshold
            let triggered = detector.feed(point: CGPoint(x: x, y: 300), timestamp: Double(step) * 0.03)
            #expect(!triggered)
        }
    }

    @Test("Respects cooldown after triggering")
    func respectsCooldown() {
        var detector = ShakeDetector(configuration: .init(
            minReversals: 2,
            minExcursionPoints: 30,
            maxWindowDuration: 0.6,
            cooldownDuration: 1.5
        ))

        let firstWave: [(CGFloat, TimeInterval)] = [
            (100, 0.00), (145, 0.04), (100, 0.08), (145, 0.12)
        ]
        let firstTriggered = firstWave.contains { detector.feed(point: CGPoint(x: $0.0, y: 100), timestamp: $0.1) }
        #expect(firstTriggered)

        // Immediately shake again inside cooldown -> must NOT fire
        let secondWave: [(CGFloat, TimeInterval)] = [
            (100, 0.50), (145, 0.54), (100, 0.58), (145, 0.62)
        ]
        let secondTriggered = secondWave.contains { detector.feed(point: CGPoint(x: $0.0, y: 100), timestamp: $0.1) }
        #expect(!secondTriggered)
    }
}
