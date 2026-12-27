import Foundation

/// Real preferences kept in the temporary folder. A plain suite name would leave one file per test
/// in `~/Library/Preferences`, even after `removePersistentDomain`.
func makeTestDefaults() -> UserDefaults {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("posa-defaults-\(UUID().uuidString)").path
    return UserDefaults(suiteName: path)!
}
