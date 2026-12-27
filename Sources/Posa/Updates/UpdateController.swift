import AppKit
import Sparkle

/// Updates from the GitHub releases, through Sparkle. Nothing is ever installed without a click, and both the
/// list of versions and the app itself must carry Posa's signature (see `SUPublicEDKey` in `Info.plist`).
@MainActor
final class UpdateController: NSObject, SPUStandardUserDriverDelegate {
    /// Version waiting for the user, found by the daily check while they were doing something else.
    private(set) var pendingVersion: String?

    private var controller: SPUStandardUpdaterController?

    /// Nil outside of a real `Posa.app` (tests, `swift run`): there is nothing to update there.
    init?(bundle: Bundle = .main) {
        guard bundle.bundleURL.pathExtension == "app", bundle.object(forInfoDictionaryKey: "SUPublicEDKey") is String else { return nil }
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: self)
    }

    var checksDaily: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set { controller?.updater.automaticallyChecksForUpdates = newValue }
    }

    /// Looks for a version now, or brings back the window of the one already found.
    func check() {
        NSApp.activate(ignoringOtherApps: true)
        controller?.checkForUpdates(nil)
    }

    // MARK: Quiet reminders: a daily check never opens a window over someone's work, the menu shows a line instead

    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        false
    }

    nonisolated func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        let version = update.displayVersionString
        MainActor.assumeIsolated { pendingVersion = handleShowingUpdate ? nil : version }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated { pendingVersion = nil }
    }
}

/// What the settings window needs to know about updates.
@MainActor
public struct UpdateSettings {
    let version: String
    let checksDaily: () -> Bool
    let setChecksDaily: (Bool) -> Void
    let check: () -> Void
}
