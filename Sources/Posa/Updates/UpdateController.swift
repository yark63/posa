import AppKit
import Sparkle

/// Updates from the GitHub releases, through Sparkle. Nothing is ever installed without a click, and both the
/// list of versions and the app itself must carry Posa's signature (see `SUPublicEDKey` in `Info.plist`).
@MainActor
final class UpdateController: NSObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    /// Called when a version is found or gone, and after every check.
    var onChange: (() -> Void)?

    private var controller: SPUStandardUpdaterController?
    private let found = FoundUpdate()

    /// Nil outside of a real `Posa.app` (tests, `swift run`): there is nothing to update there.
    init?(bundle: Bundle = .main) {
        guard bundle.bundleURL.pathExtension == "app", bundle.object(forInfoDictionaryKey: "SUPublicEDKey") is String else { return nil }
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)
    }

    /// Version waiting for the user: kept after "later" and after a restart, until it is installed or skipped.
    var pendingVersion: String? { found.version }

    var lastCheck: Date? { controller?.updater.lastUpdateCheckDate }

    var checksDaily: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set { controller?.updater.automaticallyChecksForUpdates = newValue }
    }

    /// Looks for a version now, or brings back the window of the one already found.
    func check() {
        NSApp.activate(ignoringOtherApps: true)
        controller?.checkForUpdates(nil)
    }

    // MARK: What was found

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        found.save(version: item.displayVersionString, build: item.versionString)
        onChange?()
    }

    /// Not called when the network fails: a version already found stays offered.
    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) {
        found.clear()
        onChange?()
    }

    func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice, forUpdate updateItem: SUAppcastItem, state: SPUUserUpdateState) {
        guard choice == .skip else { return }
        found.clear()
        onChange?()
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        onChange?()
    }

    // MARK: Quiet reminders: a daily check never opens a window over someone's work, a red dot shows instead

    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        false
    }
}

/// The last version found, remembered between launches. Forgotten by itself once that version is running.
@MainActor
struct FoundUpdate {
    private static let versionKey = "foundUpdateVersion", buildKey = "foundUpdateBuild"
    private let defaults: UserDefaults
    private let currentBuild: String

    init(defaults: UserDefaults = .standard, currentBuild: String? = nil) {
        self.defaults = defaults
        self.currentBuild = currentBuild ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
    }

    var version: String? {
        guard let version = defaults.string(forKey: Self.versionKey), let build = defaults.string(forKey: Self.buildKey),
              SUStandardVersionComparator.default.compareVersion(currentBuild, toVersion: build) == .orderedAscending else { return nil }
        return version
    }

    func save(version: String, build: String) {
        defaults.set(version, forKey: Self.versionKey)
        defaults.set(build, forKey: Self.buildKey)
    }

    func clear() {
        defaults.removeObject(forKey: Self.versionKey)
        defaults.removeObject(forKey: Self.buildKey)
    }
}

/// What the settings window needs to know about updates.
@MainActor
public struct UpdateSettings {
    let version: String
    let pendingVersion: () -> String?
    let lastCheck: () -> Date?
    let checksDaily: () -> Bool
    let setChecksDaily: (Bool) -> Void
    let check: () -> Void
}
