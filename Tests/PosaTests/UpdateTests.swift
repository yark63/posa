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
