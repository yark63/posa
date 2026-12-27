import AppKit
import Carbon.HIToolbox

/// One keyboard shortcut: a physical key plus Carbon modifiers.
public struct KeyCombo: Equatable, Sendable {
    public let keyCode: UInt32
    public let modifiers: UInt32

    public init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    public init(event: NSEvent) {
        var carbon = 0
        let flags = event.modifierFlags
        if flags.contains(.control) { carbon |= controlKey }
        if flags.contains(.option) { carbon |= optionKey }
        if flags.contains(.shift) { carbon |= shiftKey }
        if flags.contains(.command) { carbon |= cmdKey }
        self.init(keyCode: UInt32(event.keyCode), modifiers: UInt32(carbon))
    }

    // MARK: - Storage ("49:2048")

    public init?(storage: String) {
        let parts = storage.split(separator: ":")
        guard parts.count == 2, let key = UInt32(parts[0]), key < 128, let mods = UInt32(parts[1]) else { return nil }
        self.init(keyCode: key, modifiers: mods)
    }

    public var storage: String { "\(keyCode):\(modifiers)" }

    // MARK: - Validation

    public enum Issue: Equatable, Sendable {
        case needsModifier
        case reservedForApps
        case usedBySystem

        public var message: String {
            switch self {
            case .needsModifier: return "Ajoute ⌥, ⌃ ou ⌘ à la touche."
            case .reservedForApps: return "⌘ seul sert déjà dans toutes les apps. Essaie avec ⌥ ou ⌃."
            case .usedBySystem: return "macOS utilise déjà ce raccourci. Essaies-en un autre."
            }
        }
    }

    /// Shortcuts of other apps are not listed by macOS: see `GlobalHotKeyManager.takenElsewhere`.
    @MainActor
    public func issue() -> Issue? { issue(systemCombos: Self.enabledSystemCombos()) }

    public func issue(systemCombos: [KeyCombo]) -> Issue? {
        let strong = modifiers & UInt32(controlKey | optionKey | cmdKey)
        if strong == 0 && Self.functionKeys[Int(keyCode)] == nil { return .needsModifier }
        if systemCombos.contains(self) { return .usedBySystem }
        // A global ⌘C or ⌘⇧S would break that command everywhere
        if strong == UInt32(cmdKey) && Int(keyCode) != kVK_Space { return .reservedForApps }
        return nil
    }

    private static func enabledSystemCombos() -> [KeyCombo] {
        var result: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&result) == noErr,
              let entries = result?.takeRetainedValue() as? [[String: Any]] else { return [] }
        return entries.compactMap { entry in
            guard entry[kHISymbolicHotKeyEnabled as String] as? Bool == true,
                  let code = entry[kHISymbolicHotKeyCode as String] as? Int, (0..<128).contains(code),
                  let mods = entry[kHISymbolicHotKeyModifiers as String] as? Int, mods >= 0 else { return nil }
            return KeyCombo(keyCode: UInt32(code), modifiers: UInt32(mods & 0xFFFF))
        }
    }

    // MARK: - Display

    /// "⌥ Espace", following the current keyboard layout.
    @MainActor
    public var displayString: String {
        modifierSymbols.isEmpty ? keyLabel : "\(modifierSymbols) \(keyLabel)"
    }

    public var modifierSymbols: String {
        [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
            .filter { modifiers & UInt32($0.0) != 0 }
            .map(\.1)
            .joined()
    }

    @MainActor
    private var keyLabel: String {
        let code = Int(keyCode)
        return Self.functionKeys[code] ?? Self.namedKeys[code] ?? layoutCharacter?.uppercased() ?? "Touche \(code)"
    }

    /// Key equivalent shown next to the menu item (empty when the key has no simple character).
    @MainActor
    public var menuKeyEquivalent: String {
        if Int(keyCode) == kVK_Space { return " " }
        guard Self.functionKeys[Int(keyCode)] == nil, Self.namedKeys[Int(keyCode)] == nil else { return "" }
        return layoutCharacter?.lowercased() ?? ""
    }

    public var menuModifierMask: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
        if modifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
        if modifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        if modifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
        return flags
    }

    @MainActor
    private var layoutCharacter: String? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { buffer -> OSStatus in
            guard let layout = buffer.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return OSStatus(paramErr) }
            return UCKeyTranslate(
                layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeys, characters.count, &length, &characters
            )
        }
        guard status == noErr, length > 0 else { return nil }
        let text = String(utf16CodeUnits: characters, count: length).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private static let functionKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7",
        kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13",
        kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20"
    ]

    private static let namedKeys: [Int: String] = [
        kVK_Space: "Espace", kVK_Return: "↩", kVK_ANSI_KeypadEnter: "⌤", kVK_Tab: "⇥", kVK_Escape: "Échap",
        kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓"
    ]
}
