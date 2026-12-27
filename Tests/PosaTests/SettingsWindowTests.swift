import AppKit
import Testing
@testable import PosaCore

@MainActor
struct SettingsWindowTests {
    private func find<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        view.subviews.flatMap { ($0 as? T).map { [$0] } ?? find(type, in: $0) }
    }

    private func texts(in view: NSView) -> [String] { find(NSTextField.self, in: view).map(\.stringValue) }

    @Test func everyPageKeepsTheSameWindowSizeAndFitsItsWidth() throws {
        let controller = PreferencesWindowController(
            preferences: PreferencesStore(defaults: makeTestDefaults()), onRecordingShortcut: { _ in }, onClose: {}
        )
        let window = try #require(controller.window), root = try #require(window.contentView)
        let size = window.frame.size
        for tab in PreferencesWindowController.Tab.allCases {
            controller.select(tab)
            root.layoutSubtreeIfNeeded()
            #expect(window.frame.size == size, "\(tab)")
            for line in find(SettingsLine.self, in: root) {
                #expect(line.fittingSize.width <= line.frame.width, "\(tab)")
            }
        }
    }

    @Test func wholeLineTogglesTheSwitchOnce() throws {
        var changes: [Bool] = []
        let row = SettingsSwitchRow(title: "Essai", isOn: false) { changes.append($0) }
        row.frame = NSRect(x: 0, y: 0, width: 300, height: 22)
        let click = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: NSPoint(x: 20, y: 10), modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 0
        ))
        row.mouseUp(with: click)
        #expect(changes == [true])
    }

    private func click(_ view: NSView, in window: NSWindow) throws {
        let place = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        // The view found under the pointer, not the one we hope for
        let content = try #require(window.contentView), target = try #require(content.hitTest(content.convert(place, from: nil)))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: place, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
            if type == .leftMouseDown { target.mouseDown(with: event) } else { target.mouseUp(with: event) }
        }
    }

    @Test func clicksReachTheRoundButtonsTheLinesAndTheCross() throws {
        let preferences = PreferencesStore(defaults: makeTestDefaults())
        var closes = 0
        let controller = PreferencesWindowController(preferences: preferences, onRecordingShortcut: { _ in }, onClose: { closes += 1 })
        let window = try #require(controller.window), root = try #require(window.contentView)
        root.layoutSubtreeIfNeeded()
        #expect(find(SettingsTabButton.self, in: root).count == 5) // no updates page without updates
        try click(find(SettingsTabButton.self, in: root)[1], in: window)
        root.layoutSubtreeIfNeeded()
        #expect(texts(in: root).contains("Sortir des fichiers"))
        #expect(!preferences.movesOnDragOut)
        try click(try #require(find(SettingsLine.self, in: root).first), in: window)
        #expect(preferences.movesOnDragOut)
        try click(try #require(find(SettingsCloseButton.self, in: root).first), in: window)
        #expect(closes == 1)
    }

    @Test func onlyOneLineIsLitEvenWhenTheExitIsLost() throws {
        let controller = PreferencesWindowController(
            preferences: PreferencesStore(defaults: makeTestDefaults()), onRecordingShortcut: { _ in }, onClose: {}
        )
        let window = try #require(controller.window), root = try #require(window.contentView)
        controller.select(.shelf)
        root.layoutSubtreeIfNeeded()
        let lines = find(SettingsLine.self, in: root)
        let event = try #require(NSEvent.enterExitEvent(
            with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil
        ))
        // No `mouseExited` in between, like during a scroll
        for line in lines.prefix(3) { line.mouseEntered(with: event) }
        #expect(lines.filter(\.isHovered).count == 1 && lines[2].isHovered)
        // The pointer is not above the window: scrolling puts the last one out
        window.setFrameOrigin(NSPoint(x: NSEvent.mouseLocation.x + 50, y: NSEvent.mouseLocation.y + 50))
        let scroll = try #require(find(NSScrollView.self, in: root).first)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 60))
        #expect(lines.filter(\.isHovered).isEmpty)
    }

    @Test func keyboardClosesTheWindow() throws {
        for (key, code, flags) in [("\u{1b}", UInt16(53), NSEvent.ModifierFlags()), ("w", 13, .command)] {
            var closes = 0
            let controller = PreferencesWindowController(
                preferences: PreferencesStore(defaults: makeTestDefaults()), onRecordingShortcut: { _ in }, onClose: { closes += 1 }
            )
            let window = try #require(controller.window)
            #expect(window.canBecomeKey)
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code
            ))
            if flags.isEmpty { window.sendEvent(event) } else { _ = window.performKeyEquivalent(with: event) }
            #expect(closes == 1, "\(code)")
        }
    }

    @Test func guideShowsTheRealShortcutOrNone() throws {
        func guide(_ shortcut: String?) throws -> [String] {
            let controller = QuickGuideWindowController(
                content: .init(newShelfShortcut: shortcut, opensOnShake: false),
                onShakeChange: { _ in }, onTry: {}, onSettings: {}, onClose: {}
            )
            return texts(in: try #require(controller.window?.contentView))
        }
        #expect(try guide("⌃ P").contains { $0.contains("⌃ P") })
        #expect(try !guide(nil).contains { $0.contains("⌥") })
        // The pocket of the guide keeps the proportions of the real one
        let scale = Tokens.Layout.guidePocketWidth / Tokens.Layout.floatingWidth
        #expect(abs(Tokens.Layout.guidePocketHeight - Tokens.Layout.floatingHeight * scale) < 1)
        #expect(abs(Tokens.Layout.guidePocketFrontHeight - Tokens.Layout.pocketFrontHeight * scale) < 1)
    }
}
