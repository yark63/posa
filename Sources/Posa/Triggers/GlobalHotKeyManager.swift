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

    private final class Registration: @unchecked Sendable {
        weak var manager: GlobalHotKeyManager?
        var hotKeyRefs: [EventHotKeyRef] = []
        var eventHandlerRef: EventHandlerRef?

        init(_ manager: GlobalHotKeyManager) { self.manager = manager }

        func unregister() {
            for ref in hotKeyRefs { UnregisterEventHotKey(ref) }
            hotKeyRefs.removeAll(keepingCapacity: false)
            if let ref = eventHandlerRef {
                RemoveEventHandler(ref)
                eventHandlerRef = nil
            }
        }
    }

    private static let signature: OSType = 0x504F5341 // 'POSA'
    nonisolated(unsafe) private var registration: Registration?

    public var onAction: ((Action) -> Void)?
    /// Shortcuts another app keeps for itself: pressing them does nothing in Posa.
    public private(set) var takenElsewhere: Set<Action> = []

    public init() {}

    deinit {
        guard let registration else { return }
        if Thread.isMainThread {
            registration.unregister()
        } else {
            DispatchQueue.main.async { registration.unregister() }
        }
    }

    public func register(_ combos: [Action: KeyCombo]) {
        unregisterAll()
        guard !combos.isEmpty else { return }

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let reg = Registration(self)
        let userData = Unmanaged.passUnretained(reg).toOpaque()
        var handlerRef: EventHandlerRef?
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

                let reg = Unmanaged<Registration>.fromOpaque(userData).takeUnretainedValue()
                Task { @MainActor in
                    reg.manager?.onAction?(action)
                }
                return noErr
            },
            1,
            &eventType,
            userData,
            &handlerRef
        )

        guard status == noErr else { return }
        reg.eventHandlerRef = handlerRef
        registration = reg

        for (action, combo) in combos {
            register(action: action, keyCode: combo.keyCode, modifiers: combo.modifiers, into: reg)
        }
    }

    public func unregisterAll() {
        takenElsewhere = []
        registration?.unregister()
        registration = nil
    }

    private func register(action: Action, keyCode: UInt32, modifiers: UInt32, into reg: Registration) {
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: action.rawValue)
        // macOS only reveals an exclusive owner to whoever also asks for exclusivity, so it is asked for and given back at once.
        // An app that merely shares the shortcut stays invisible, but then Posa receives it too.
        var probe: EventHotKeyRef?
        let options = OptionBits(kEventHotKeyExclusive)
        if RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), options, &probe) == noErr, let probe {
            UnregisterEventHotKey(probe)
        } else {
            takenElsewhere.insert(action)
        }
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            id,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr, let ref {
            reg.hotKeyRefs.append(ref)
        } else {
            takenElsewhere.insert(action)
        }
    }
}
