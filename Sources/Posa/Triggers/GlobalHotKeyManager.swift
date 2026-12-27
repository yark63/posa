import Carbon.HIToolbox
import Foundation

/// Global hotkey registration powered by Carbon `RegisterEventHotKey`.
/// Requires ZERO macOS Accessibility or Input Monitoring permissions and consumes 0% idle CPU.
@MainActor
public final class GlobalHotKeyManager {
    public enum Action: UInt32, CaseIterable, Sendable {
        case newFloatingShelf = 1
        case clipboardToShelf = 2
        case reopenLastShelf = 3
        case focusShelf = 4
        case closeAllShelves = 5
        case toggleDocking = 6

        public var label: String {
            switch self {
            case .newFloatingShelf: return "Nouvelle étagère flottante"
            case .clipboardToShelf: return "Presse-papiers vers l'étagère"
            case .reopenLastShelf: return "Rouvrir la dernière étagère fermée"
            case .focusShelf: return "Activer l'étagère suivante"
            case .closeAllShelves: return "Fermer toutes les étagères"
            case .toggleDocking: return "Ranger ou sortir toutes les étagères"
            }
        }

        /// Two keys at most, and none for the rarer actions. All of them can be changed in the preferences.
        public var defaultCombo: KeyCombo? {
            let key: Int
            switch self {
            case .newFloatingShelf: key = kVK_Space
            case .clipboardToShelf: key = kVK_ANSI_V
            case .reopenLastShelf: key = kVK_ANSI_Z
            case .focusShelf, .closeAllShelves, .toggleDocking: return nil
            }
            return KeyCombo(keyCode: UInt32(key), modifiers: UInt32(optionKey))
        }
    }

    private static let signature: OSType = 0x504F5341 // 'POSA'
    private var hotKeyRefs: [EventHotKeyRef?] = []
    private var eventHandlerRef: EventHandlerRef?

    public var onAction: ((Action) -> Void)?

    public init() {}

    public func register(_ combos: [Action: KeyCombo]) {
        unregisterAll()
        guard !combos.isEmpty else { return }

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let selfPointer = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, eventRef, userData -> OSStatus in
                guard let eventRef, let userData else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let err = GetEventParameter(
                    eventRef,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard err == noErr,
                      hotKeyID.signature == GlobalHotKeyManager.signature,
                      let action = Action(rawValue: hotKeyID.id) else {
                    return OSStatus(eventNotHandledErr)
                }

                let manager = Unmanaged<GlobalHotKeyManager>.fromOpaque(userData).takeUnretainedValue()
                Task { @MainActor in
                    manager.onAction?(action)
                }
                return noErr
            },
            1,
            &eventType,
            selfPointer,
            &eventHandlerRef
        )

        guard status == noErr else { return }

        for (action, combo) in combos {
            register(action: action, keyCode: combo.keyCode, modifiers: combo.modifiers)
        }
    }

    public func unregisterAll() {
        for ref in hotKeyRefs {
            if let ref {
                UnregisterEventHotKey(ref)
            }
        }
        hotKeyRefs.removeAll(keepingCapacity: false)

        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
    }

    private func register(action: Action, keyCode: UInt32, modifiers: UInt32) {
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: action.rawValue)
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            id,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr {
            hotKeyRefs.append(ref)
        }
    }
}
