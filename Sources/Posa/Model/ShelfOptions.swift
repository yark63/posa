import Foundation

public enum ShelfColor: String, Codable, CaseIterable, Sendable {
    case red, orange, yellow, green, teal, blue, purple, pink

    public var label: String {
        switch self {
        case .red: return "Rouge"
        case .orange: return "Orange"
        case .yellow: return "Jaune"
        case .green: return "Vert"
        case .teal: return "Turquoise"
        case .blue: return "Bleu"
        case .purple: return "Violet"
        case .pink: return "Rose"
        }
    }
}

public enum ShelfSort: String, Codable, CaseIterable, Sendable {
    case dateAdded, nameAscending, nameDescending, kind, size

    public var label: String {
        switch self {
        case .dateAdded: return "Date d'ajout"
        case .nameAscending: return "Nom (A-Z)"
        case .nameDescending: return "Nom (Z-A)"
        case .kind: return "Type"
        case .size: return "Taille (plus gros d'abord)"
        }
    }

    public func sorted(_ items: [ShelfItem]) -> [ShelfItem] {
        func byName(_ a: ShelfItem, _ b: ShelfItem) -> ComparisonResult {
            a.displayName.localizedStandardCompare(b.displayName)
        }
        switch self {
        case .dateAdded: return items.sorted { $0.addedAt < $1.addedAt }
        case .nameAscending: return items.sorted { byName($0, $1) == .orderedAscending }
        case .nameDescending: return items.sorted { byName($0, $1) == .orderedDescending }
        case .kind:
            return items.sorted {
                $0.fileExtensionLabel == $1.fileExtensionLabel
                    ? byName($0, $1) == .orderedAscending
                    : $0.fileExtensionLabel < $1.fileExtensionLabel
            }
        case .size: return items.sorted { $0.byteSize > $1.byteSize }
        }
    }
}
