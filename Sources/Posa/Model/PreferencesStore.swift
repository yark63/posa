import Foundation

/// Lightweight local preferences stored in `UserDefaults`. Zero cloud sync, zero telemetry.
@MainActor
public final class PreferencesStore {
    private enum Key {
        static let notchTriggerEnabled = "posa.trigger.notchEnabled"
        static let shakeTriggerEnabled = "posa.trigger.shakeEnabled"
        static let shakeSensitivity = "posa.trigger.shakeSensitivity"

        static func shortcut(_ action: GlobalHotKeyManager.Action) -> String {
            switch action {
            case .newFloatingShelf: return "posa.shortcut.newShelf"
            case .clipboardToShelf: return "posa.shortcut.clipboard"
            case .reopenLastShelf: return "posa.shortcut.reopen"
            case .focusShelf: return "posa.shortcut.focus"
            case .closeAllShelves: return "posa.shortcut.closeAll"
            case .toggleDocking: return "posa.shortcut.toggleDocking"
            }
        }
    }

    private static let noShortcut = "none"

    public enum ShakeSensitivity: String, CaseIterable, Sendable {
        case low
        case medium
        case high

        public var label: String {
            switch self {
            case .low: return "Faible (secousse appuyée)"
            case .medium: return "Normale (recommandée)"
            case .high: return "Sensible (secousse légère)"
            }
        }

        public var minReversals: Int {
            switch self {
            case .low: return 4
            case .medium: return 3
            case .high: return 3
            }
        }

        public var minExcursionPoints: CGFloat {
            switch self {
            case .low: return 48
            case .medium: return 36
            case .high: return 24
            }
        }
    }

    fileprivate let defaults: UserDefaults
    public var onChange: (() -> Void)?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Enabled by default (zero permissions, zero CPU).
    public var notchTriggerEnabled: Bool {
        get {
            if defaults.object(forKey: Key.notchTriggerEnabled) == nil {
                return true
            }
            return defaults.bool(forKey: Key.notchTriggerEnabled)
        }
        set {
            defaults.set(newValue, forKey: Key.notchTriggerEnabled)
            onChange?()
        }
    }

    /// Strictly opt-in (off by default): the pointer is only observed once the user turns this on. No permission needed.
    public var shakeTriggerEnabled: Bool {
        get { defaults.bool(forKey: Key.shakeTriggerEnabled) }
        set {
            defaults.set(newValue, forKey: Key.shakeTriggerEnabled)
            onChange?()
        }
    }

    public var shakeSensitivity: ShakeSensitivity {
        get {
            guard let raw = defaults.string(forKey: Key.shakeSensitivity),
                  let parsed = ShakeSensitivity(rawValue: raw) else {
                return .medium
            }
            return parsed
        }
        set {
            defaults.set(newValue.rawValue, forKey: Key.shakeSensitivity)
            onChange?()
        }
    }

    /// `nil` when the user removed the shortcut.
    public func shortcut(for action: GlobalHotKeyManager.Action) -> KeyCombo? {
        guard let raw = defaults.string(forKey: Key.shortcut(action)) else { return action.defaultCombo }
        return raw == Self.noShortcut ? nil : KeyCombo(storage: raw) ?? action.defaultCombo
    }

    public func setShortcut(_ combo: KeyCombo?, for action: GlobalHotKeyManager.Action) {
        defaults.set(combo?.storage ?? Self.noShortcut, forKey: Key.shortcut(action))
        onChange?()
    }

    public var shortcuts: [GlobalHotKeyManager.Action: KeyCombo] {
        var result: [GlobalHotKeyManager.Action: KeyCombo] = [:]
        for action in GlobalHotKeyManager.Action.allCases {
            result[action] = shortcut(for: action)
        }
        return result
    }
}

// MARK: - Shelf behaviour

public enum DragModifier: String, CaseIterable, Sendable {
    case off, shift, control, command

    public var label: String {
        switch self {
        case .off: return "Désactivé"
        case .shift: return "Maintenir ⇧ Majuscule"
        case .control: return "Maintenir ⌃ Contrôle"
        case .command: return "Maintenir ⌘ Commande"
        }
    }
}

public enum CloseAfterDragOut: String, CaseIterable, Sendable {
    case never, whenMoved, always

    public var label: String {
        switch self {
        case .never: return "Jamais"
        case .whenMoved: return "Quand tout a été déplacé"
        case .always: return "Quand tout est sorti"
        }
    }
}

public enum DoubleClickAction: String, CaseIterable, Sendable {
    case quickLook, open, reveal

    public var label: String {
        switch self {
        case .quickLook: return "Coup d'œil"
        case .open: return "Ouvrir le fichier"
        case .reveal: return "Afficher dans le Finder"
        }
    }
}

public enum NewShelfPosition: String, CaseIterable, Sendable {
    case cursor, topLeft, topRight, bottomLeft, bottomRight, center

    public var label: String {
        switch self {
        case .cursor: return "Près du curseur"
        case .topLeft: return "En haut à gauche"
        case .topRight: return "En haut à droite"
        case .bottomLeft: return "En bas à gauche"
        case .bottomRight: return "En bas à droite"
        case .center: return "Au centre"
        }
    }
}

public enum AddTarget: String, CaseIterable, Sendable {
    case openShelf, newShelf

    public var label: String { self == .openShelf ? "Dans l'étagère ouverte" : "Dans une nouvelle étagère" }
}

public enum MenuBarIcon: String, CaseIterable, Sendable {
    /// Posa's own sign, drawn by `PosaMark`; the others are SF Symbols named by their raw value.
    case posa
    case tray = "tray.2"
    case trayFull = "tray.full"
    case stack = "square.stack"
    case squares = "square.on.square"

    public var label: String {
        switch self {
        case .posa: return "Posa"
        case .tray: return "Bacs"
        case .trayFull: return "Bac plein"
        case .stack: return "Pile"
        case .squares: return "Carrés"
        }
    }
}

/// A folder whose new files open a shelf, with the rules a file must meet.
public struct WatchedFolder: Codable, Hashable, Sendable {
    public var url: URL
    public var includesSubfolders = false
    public var separateShelves = false
    /// Lowercase, without the dot. Empty accepts every type.
    public var extensions: [String] = []
    public var nameContains = ""
    public var minimumMegabytes = 0.0
    public var nameExcludes = ""
    /// One matching rule is enough, instead of all of them. `nameExcludes` always applies.
    public var matchesAny = false

    public init(url: URL) { self.url = url }

    /// Rules added later are missing from older settings: they must never make a saved folder unreadable.
    public init(from decoder: Decoder) throws {
        // The first version stored bare folders
        if let bare = try? decoder.singleValueContainer().decode(URL.self) {
            url = bare
            return
        }
        let values = try decoder.container(keyedBy: CodingKeys.self)
        url = try values.decode(URL.self, forKey: .url)
        includesSubfolders = try values.decodeIfPresent(Bool.self, forKey: .includesSubfolders) ?? false
        separateShelves = try values.decodeIfPresent(Bool.self, forKey: .separateShelves) ?? false
        extensions = try values.decodeIfPresent([String].self, forKey: .extensions) ?? []
        nameContains = try values.decodeIfPresent(String.self, forKey: .nameContains) ?? ""
        minimumMegabytes = try values.decodeIfPresent(Double.self, forKey: .minimumMegabytes) ?? 0
        nameExcludes = try values.decodeIfPresent(String.self, forKey: .nameExcludes) ?? ""
        matchesAny = try values.decodeIfPresent(Bool.self, forKey: .matchesAny) ?? false
    }

    public func accepts(name: String, bytes: Int64) -> Bool {
        if !nameExcludes.isEmpty, name.localizedStandardContains(nameExcludes) { return false }
        var checks: [Bool] = []
        if !extensions.isEmpty { checks.append(extensions.contains((name as NSString).pathExtension.lowercased())) }
        if !nameContains.isEmpty { checks.append(name.localizedStandardContains(nameContains)) }
        if minimumMegabytes > 0 { checks.append(Double(bytes) >= minimumMegabytes * 1_000_000) }
        guard !checks.isEmpty else { return true }
        return matchesAny ? checks.contains(true) : !checks.contains(false)
    }

    public static func parseExtensions(_ text: String) -> [String] {
        text.lowercased().components(separatedBy: CharacterSet(charactersIn: " ,;"))
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".*")) }.filter { !$0.isEmpty }
    }

    public var summary: String {
        var parts: [String] = []
        if !extensions.isEmpty { parts.append(extensions.joined(separator: ", ")) }
        if !nameContains.isEmpty { parts.append("« \(nameContains) »") }
        if minimumMegabytes > 0 { parts.append("dès \(minimumMegabytes.formatted()) Mo") }
        if matchesAny, parts.count > 1 { parts = [parts.joined(separator: " ou ")] }
        if !nameExcludes.isEmpty { parts.append("sauf « \(nameExcludes) »") }
        if includesSubfolders { parts.append("sous-dossiers") }
        return parts.isEmpty ? "Tous les fichiers" : parts.joined(separator: " · ")
    }
}

/// An action saved with its parameters, shown under its own name.
public struct CustomAction: Codable, Hashable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    public var action: FileAction

    public init(name: String, action: FileAction) {
        self.name = name
        self.action = action
    }
}

extension PreferencesStore {
    /// Off by default: files always leave as copies unless the user ticks this.
    public var movesOnDragOut: Bool { get { flag("posa.shelf.moveOnDragOut") } set { set(newValue, "posa.shelf.moveOnDragOut") } }
    /// By default a shelf closes once all its files are out, copied or moved. ⌘Z reopens it.
    public var closeAfterDragOut: CloseAfterDragOut {
        get { choice("posa.shelf.closeAfterDragOut", .always) } set { set(newValue.rawValue, "posa.shelf.closeAfterDragOut") }
    }
    public var dragModifier: DragModifier {
        get { choice("posa.trigger.modifier", .off) } set { set(newValue.rawValue, "posa.trigger.modifier") }
    }
    public var doubleClickAction: DoubleClickAction {
        get { choice("posa.shelf.doubleClick", .quickLook) } set { set(newValue.rawValue, "posa.shelf.doubleClick") }
    }
    public var newShelfPosition: NewShelfPosition {
        get { choice("posa.shelf.position", .cursor) } set { set(newValue.rawValue, "posa.shelf.position") }
    }
    public var addTarget: AddTarget {
        get { choice("posa.shelf.addTarget", .openShelf) } set { set(newValue.rawValue, "posa.shelf.addTarget") }
    }
    public var defaultSort: ShelfSort {
        get { choice("posa.shelf.sort", .dateAdded) } set { set(newValue.rawValue, "posa.shelf.sort") }
    }
    public var menuBarIcon: MenuBarIcon {
        get { choice("posa.ui.menuBarIcon", .posa) } set { set(newValue.rawValue, "posa.ui.menuBarIcon") }
    }
    public var docksAfterDrop: Bool { get { flag("posa.shelf.dockAfterDrop") } set { set(newValue, "posa.shelf.dockAfterDrop") } }
    public var snapsToEdges: Bool { get { flag("posa.shelf.snap") } set { set(newValue, "posa.shelf.snap") } }
    public var collapsesOnClickOutside: Bool { get { flag("posa.shelf.collapseOutside") } set { set(newValue, "posa.shelf.collapseOutside") } }
    public var focusesNewShelf: Bool { get { flag("posa.shelf.focus") } set { set(newValue, "posa.shelf.focus") } }
    public var showsList: Bool { get { flag("posa.shelf.list") } set { set(newValue, "posa.shelf.list") } }

    public static let maxInstantActions = 4
    public static let defaultInstantActions: [FileAction] = [.airDrop, .zip, .convert(.jpeg), .makePDF]

    /// Targets shown under an empty shelf during a drag. An empty list turns them off.
    public var instantActions: [FileAction] {
        get { Array(decoded("posa.actions.instant", Self.defaultInstantActions).prefix(Self.maxInstantActions)) }
        set { encode(Array(newValue.prefix(Self.maxInstantActions)), "posa.actions.instant") }
    }
    public var customActions: [CustomAction] {
        get { decoded("posa.actions.custom", []) } set { encode(newValue, "posa.actions.custom") }
    }
    public var watchedFolders: [WatchedFolder] {
        get { decoded("posa.watch.folders", []) } set { encode(newValue, "posa.watch.folders") }
    }
    /// Each new shelf gets the least used color among the open ones.
    public var colorsNewShelves: Bool { get { flag("posa.shelf.autoColor") } set { set(newValue, "posa.shelf.autoColor") } }

    nonisolated static let plainTextKey = "posa.text.plain"
    /// Text keeps its formatting unless this is on.
    public var usesPlainText: Bool { get { flag(Self.plainTextKey) } set { set(newValue, Self.plainTextKey) } }
    public var closesAfterAction: Bool { get { flag("posa.actions.closeAfter") } set { set(newValue, "posa.actions.closeAfter") } }
    public var ignoresEdgeDoubleClick: Bool { get { flag("posa.shelf.noDoubleClickDock") } set { set(newValue, "posa.shelf.noDoubleClickDock") } }
    public var hidesRecentActions: Bool { get { flag("posa.actions.hideRecent") } set { set(newValue, "posa.actions.hideRecent") } }
    /// Always on top of the shelf menu, in this order.
    public var favoriteActions: [FileAction] {
        get { decoded("posa.actions.favorites", []) } set { encode(newValue, "posa.actions.favorites") }
    }
    /// Where the files made by the actions are kept. `nil` leaves them temporary, deleted when Posa quits.
    public var resultsFolder: URL? {
        get { decoded("posa.actions.resultsFolder", nil) }
        set {
            if let newValue { encode(newValue, "posa.actions.resultsFolder") } else {
                defaults.removeObject(forKey: "posa.actions.resultsFolder")
                onChange?()
            }
        }
    }
    /// True once, for someone who has never used Posa on this Mac.
    public func takeFirstLaunch() -> Bool {
        let known = defaults.dictionaryRepresentation().keys.contains { $0.hasPrefix("posa.") }
        if !known { defaults.set(true, forKey: "posa.guide.shown") }
        return !known
    }

    public static let maxRecentActions = 3
    public var recentActions: [FileAction] { decoded("posa.actions.recent", []) }

    /// Kept silent: remembering an action must not reload the whole app.
    public func remember(_ action: FileAction) {
        let actions = Array(([action] + recentActions.filter { $0 != action }).prefix(Self.maxRecentActions))
        if let data = try? JSONEncoder().encode(actions) { defaults.set(data, forKey: "posa.actions.recent") }
    }

    /// Back to the original settings. What the user built (actions, folders, ignored apps, shortcuts) is kept.
    public func resetSettings() {
        let kept = ["posa.guide.shown", "posa.actions.custom", "posa.actions.favorites", "posa.actions.resultsFolder", "posa.watch.folders", "posa.trigger.ignoredApps"]
        for key in defaults.dictionaryRepresentation().keys
        where key.hasPrefix("posa.") && !key.hasPrefix("posa.shortcut.") && !kept.contains(key) {
            defaults.removeObject(forKey: key)
        }
        onChange?()
    }
    /// Bundle identifiers of the apps where shaking and the modifier key do nothing.
    public var ignoredApps: [String] {
        get { decoded("posa.trigger.ignoredApps", []) } set { encode(newValue, "posa.trigger.ignoredApps") }
    }

    private func flag(_ key: String) -> Bool { defaults.bool(forKey: key) }

    private func choice<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
        guard let raw = defaults.string(forKey: key), let value = T(rawValue: raw) else { return fallback }
        return value
    }

    private func decoded<T: Decodable>(_ key: String, _ fallback: T) -> T {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) } ?? fallback
    }

    /// In a list, only the unreadable values are left out.
    private func decoded<T: Decodable>(_ key: String, _ fallback: [T]) -> [T] {
        guard let values = decoded(key, nil as [Lossy<T>]?) else { return fallback }
        let readable = values.compactMap(\.value)
        return readable.isEmpty && !values.isEmpty ? fallback : readable
    }

    private func encode<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { set(data, key) }
    }

    private func set(_ value: Any, _ key: String) {
        defaults.set(value, forKey: key)
        onChange?()
    }
}
