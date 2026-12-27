import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import PosaCore

/// One at a time on the main thread, like the app: AppKit's pasteboards crash when read from several threads.
@MainActor
@Suite("NotchScreenGeometry & PasteboardIngester", .serialized)
struct GeometryAndIngesterTests {

    @Test("Hardware notch screen centers trigger over camera housing and expands symmetrically")
    func hardwareNotchGeometry() {
        let geom = NotchScreenGeometry(
            hasHardwareNotch: true,
            screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            notchWidth: 184,
            barHeight: 38
        )

        let resting = geom.restingTriggerFrame
        #expect(resting.midX == 756)
        #expect(resting.maxY == 982)
        #expect(resting.width == 184)
        #expect(resting.height == 38)

        let expanded = geom.expandedBarFrame(wingWidth: 118)
        #expect(expanded.midX == 756)
        #expect(expanded.maxY == 982)
        #expect(expanded.width == 420.0)
        #expect(expanded.height == 38)
    }

    @Test("External monitor without notch uses 4pt top-edge trigger and 36pt dark capsule")
    func externalDisplayGeometry() {
        let geom = NotchScreenGeometry(
            hasHardwareNotch: false,
            screenFrame: CGRect(x: 1512, y: 0, width: 2560, height: 1440),
            notchWidth: 0,
            barHeight: Tokens.Layout.notchHeight
        )

        let resting = geom.restingTriggerFrame
        #expect(resting.midX == 2792.0)
        #expect(resting.maxY == 1440)
        #expect(resting.height == Tokens.Layout.notchTriggerStripHeight)

        let expanded = geom.expandedBarFrame(wingWidth: 110)
        #expect(expanded.midX == 2792.0)
        #expect(expanded.maxY == 1440)
        #expect(expanded.height == Tokens.Layout.notchHeight)
        #expect(expanded.width >= 210)
    }

    @Test("PasteboardIngester turns web URL strings into webURL items without creating temp files")
    func ingestsBareWebURLString() {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        pb.clearContents()
        pb.setString("https://github.com/yark63/posa", forType: .string)

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("posa-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let items = PasteboardIngester.extractItems(from: pb, tempDirectory: tempDir)
        #expect(items.count == 1)
        if case .webURL(let url, _) = items.first?.kind {
            #expect(url.absoluteString == "https://github.com/yark63/posa")
        } else {
            Issue.record("Expected webURL item")
        }
        #expect(items.first?.managedTemporaryURL == nil)
    }

    @Test("PasteboardIngester turns plain text into text item with managed temporary file")
    func ingestsPlainTextWithManagedTemp() {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        pb.clearContents()
        pb.setString("Notes importantes pour Posa", forType: .string)

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("posa-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let items = PasteboardIngester.extractItems(from: pb, tempDirectory: tempDir)
        #expect(items.count == 1)
        #expect(items.first?.displayName == "Notes importantes pour Posa")
        #expect(items.first?.managedTemporaryURL != nil)
        if let tempURL = items.first?.managedTemporaryURL {
            #expect(FileManager.default.fileExists(atPath: tempURL.path))
        }
    }

    @Test("Design tokens maintain concentric corners, the pocket's proportions, and circular glass droplets")
    func designTokenRatiosAreExact() {
        // Pocket: both buttons share one size, and the last one is clear of the rounded corner
        #expect(Tokens.Layout.lipActionChipSize == Tokens.Layout.closeButtonSize)
        #expect(Tokens.Layout.pocketButtonInset - Tokens.Layout.closeButtonSize / 2 == 14)
        // The files reach into the pocket, and its back shows between them and the front
        #expect(Tokens.Layout.pocketCardTop + Tokens.Layout.pocketCardHeight > Tokens.Layout.pocketFrontTop)
        #expect(Tokens.Layout.pocketBackTop < Tokens.Layout.pocketFrontTop)
        #expect(Tokens.Layout.pocketBackTop + Tokens.Layout.pocketBackHeight > Tokens.Layout.pocketFrontTop + Tokens.Layout.pocketMouthRadius)
        // Detail gallery: outer 26 - padding 12 == inner 14
        #expect(Tokens.Layout.detailCornerRadius - Tokens.Layout.detailPadding == Tokens.Layout.tileCornerRadius)
        // Instant Action droplets preserve exact circular geometry and placement math
        #expect(Tokens.Layout.instantTargetSize == Tokens.Layout.quickActionPillHeight)
        #expect(Tokens.Layout.lipActionChipSize >= 22)
    }

    @Test("SpringChannel settles cleanly to target with zero overshoot when critically damped")
    func springChannelSettlesSmoothly() {
        var spring = SpringChannel(value: 0, stiffness: 360, damping: 38, epsilon: 0.002)
        spring.target = 1.0

        var maxSeen: CGFloat = 0
        var settled = false
        for _ in 0..<120 { // 1 second at 120 Hz
            let moving = spring.step(dt: 1.0 / 120.0)
            maxSeen = max(maxSeen, spring.value)
            if !moving {
                settled = true
                break
            }
        }
        #expect(settled)
        #expect(spring.value == 1.0)
        #expect(maxSeen <= 1.005) // critically damped: no wobble
    }
}
