import AppKit
import PosaCore

@MainActor
private func launchPosa() {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}

launchPosa()
