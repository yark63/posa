import Carbon.HIToolbox
import Foundation
import Testing
@testable import PosaCore

@MainActor
@Suite("Keyboard shortcuts")
struct KeyComboTests {
    @Test("Defaults use a single modifier, are all different and valid")
    func defaultsAreSimple() {
        let combos = GlobalHotKeyManager.Action.allCases.compactMap(\.defaultCombo)
        for (index, combo) in combos.enumerated() {
            #expect(combo.modifierSymbols.count == 1)
            #expect(combo.issue(systemCombos: []) == nil)
            #expect(!combos.dropFirst(index + 1).contains(combo))
        }
        #expect(combos[0].displayString == "⌥ Espace")
    }

    @Test("A shortcut survives a relaunch, and a removed one stays removed")
    func persists() {
        let defaults = makeTestDefaults()
        let preferences = PreferencesStore(defaults: defaults)
        let combo = KeyCombo(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(controlKey))

        preferences.setShortcut(combo, for: .newFloatingShelf)
        preferences.setShortcut(nil, for: .reopenLastShelf)

        let reloaded = PreferencesStore(defaults: defaults)
        #expect(reloaded.shortcut(for: .newFloatingShelf) == combo)
        #expect(reloaded.shortcut(for: .reopenLastShelf) == nil)
        #expect(reloaded.shortcuts.count == 2)

        defaults.set("garbage", forKey: "posa.shortcut.newShelf")
        #expect(reloaded.shortcut(for: .newFloatingShelf) == GlobalHotKeyManager.Action.newFloatingShelf.defaultCombo)
    }

    @Test("Refuses shortcuts that would break typing, other apps or macOS")
    func refusesDangerousCombos() {
        func issue(_ key: Int, _ modifiers: Int, system: [KeyCombo] = []) -> KeyCombo.Issue? {
            KeyCombo(keyCode: UInt32(key), modifiers: UInt32(modifiers)).issue(systemCombos: system)
        }
        #expect(issue(kVK_ANSI_A, 0) == .needsModifier)
        #expect(issue(kVK_ANSI_A, shiftKey) == .needsModifier)
        #expect(issue(kVK_ANSI_C, cmdKey) == .reservedForApps)
        #expect(issue(kVK_ANSI_S, cmdKey | shiftKey) == .reservedForApps)
        #expect(issue(kVK_F6, 0) == nil)
        #expect(issue(kVK_Space, optionKey) == nil)
        let spotlight = KeyCombo(keyCode: UInt32(kVK_Space), modifiers: UInt32(cmdKey))
        #expect(issue(kVK_Space, cmdKey, system: [spotlight]) == .usedBySystem)
    }
}
