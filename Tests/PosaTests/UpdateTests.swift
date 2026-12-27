import AppKit
import Testing
@testable import PosaCore

@MainActor
struct UpdateTests {
    private func texts(in view: NSView) -> [String] {
        view.subviews.flatMap { [($0 as? NSTextField)?.stringValue].compactMap { $0 } + texts(in: $0) }
    }

    @Test func nothingIsCheckedOutsideTheRealApp() {
        #expect(UpdateController() == nil)
    }

    @Test func menuOffersAFoundVersionOnly() {
        let controller = StatusBarController()
        #expect(!texts(in: controller.makePopoverRootView()).contains { $0.hasPrefix("Installer Posa") })
        controller.pendingUpdateProvider = { "0.3.0" }
        #expect(texts(in: controller.makePopoverRootView()).contains("Installer Posa 0.3.0"))
    }

    @Test func foundVersionSurvivesARestartUntilInstalledOrSkipped() {
        let defaults = makeTestDefaults()
        FoundUpdate(defaults: defaults, currentBuild: "2").save(version: "0.10.0", build: "10")
        #expect(FoundUpdate(defaults: defaults, currentBuild: "2").version == "0.10.0")
        #expect(FoundUpdate(defaults: defaults, currentBuild: "10").version == nil)
        #expect(FoundUpdate(defaults: defaults, currentBuild: "11").version == nil)
        FoundUpdate(defaults: defaults, currentBuild: "2").clear()
        #expect(FoundUpdate(defaults: defaults, currentBuild: "2").version == nil)
    }

    @Test func menuBarIconKeepsItsSizeAndGivesRoomToTheDot() throws {
        for icon in MenuBarIcon.allCases {
            let plain = try #require(StatusBarController.image(for: icon)), badged = UpdateBadge.makeRoom(in: plain)
            #expect(badged.size == plain.size && badged.isTemplate, "\(icon)")
            let top = UpdateBadge.center(on: plain.size, barHeight: 22).y - plain.size.height / 2 + Tokens.Layout.updateBadgeSize / 2
            #expect(top <= 11, "\(icon)")
        }
    }

    @Test func settingsPageOffersTheFoundVersionOnly() throws {
        var pending: String?
        let updates = UpdateSettings(
            version: "0.2.0", pendingVersion: { pending }, lastCheck: { nil }, checksDaily: { true }, setChecksDaily: { _ in }, check: {}
        )
        let controller = PreferencesWindowController(
            preferences: PreferencesStore(defaults: makeTestDefaults()), updates: updates, onRecordingShortcut: { _ in }, onClose: {}
        )
        let root = try #require(controller.window?.contentView)
        controller.select(.updates)
        #expect(texts(in: root).contains("Posa 0.2.0") && texts(in: root).contains("Pas encore vérifié."))
        pending = "0.3.0"
        controller.select(.updates)
        #expect(texts(in: root).contains("Posa 0.3.0 est disponible"))
    }

    /// A list or an app that is not signed must never be accepted: these keys may not disappear by accident.
    @Test func infoPlistKeepsUpdatesStrict() throws {
        let url = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Resources/Info.plist")
        let info = try #require(NSDictionary(contentsOf: url.standardized) as? [String: Any])
        #expect(info["SURequireSignedFeed"] as? Bool == true)
        #expect(info["SUVerifyUpdateBeforeExtraction"] as? Bool == true)
        #expect(info["SUAllowsAutomaticUpdates"] as? Bool == false)
        #expect((info["SUFeedURL"] as? String)?.hasPrefix("https://github.com/yark63/posa/") == true)
        #expect(Data(base64Encoded: info["SUPublicEDKey"] as? String ?? "")?.count == 32)
    }
}
