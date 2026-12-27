import Foundation

public enum ImageFormat: String, Codable, CaseIterable, Sendable {
    case jpeg, png, heic, tiff

    public var label: String { rawValue.uppercased() }

    var typeIdentifier: String {
        switch self {
        case .jpeg: return "public.jpeg"
        case .png: return "public.png"
        case .heic: return "public.heic"
        case .tiff: return "public.tiff"
        }
    }

    var fileExtension: String { self == .jpeg ? "jpg" : rawValue }
}

public enum CompressionLevel: String, Codable, CaseIterable, Sendable {
    case light, medium, strong

    public var label: String {
        switch self {
        case .light: return "Légère (presque invisible)"
        case .medium: return "Moyenne (recommandée)"
        case .strong: return "Forte (fichier très léger)"
        }
    }

    var quality: Double {
        switch self {
        case .light: return 0.8
        case .medium: return 0.6
        case .strong: return 0.35
        }
    }
}

public enum StitchDirection: String, Codable, CaseIterable, Sendable {
    case vertical, horizontal

    public var label: String { self == .vertical ? "L'une sous l'autre" : "Côte à côte" }
}

/// One local action with its parameters. The same value drives the shelf menu, the saved custom actions
/// and the instant actions shown under an empty shelf.
public enum FileAction: Codable, Hashable, Sendable {
    case airDrop
    case mail
    case messages
    case zip
    case resize(maxSide: Int)
    case convert(ImageFormat)
    case compress(CompressionLevel)
    case stitch(StitchDirection)
    case makePDF
    case removeMetadata
    case extractText
    case copyTo(folder: URL)
    case moveTo(folder: URL)
    case openWith(app: URL)

    public var needsImages: Bool {
        switch self {
        case .resize, .convert, .compress, .stitch, .makePDF, .removeMetadata, .extractText: return true
        case .airDrop, .mail, .messages, .zip, .copyTo, .moveTo, .openWith: return false
        }
    }

    public var symbolName: String {
        switch self {
        case .airDrop: return "dot.radiowaves.left.and.right"
        case .mail: return "envelope"
        case .messages: return "message"
        case .zip: return "archivebox"
        case .resize: return "arrow.down.right.and.arrow.up.left"
        case .convert: return "arrow.triangle.2.circlepath"
        case .compress: return "rectangle.compress.vertical"
        case .stitch: return "square.split.1x2"
        case .makePDF: return "doc.richtext"
        case .removeMetadata: return "eye.slash"
        case .extractText: return "text.viewfinder"
        case .copyTo: return "folder.badge.plus"
        case .moveTo: return "folder"
        case .openWith: return "arrow.up.forward.app"
        }
    }

    /// Full name with the parameters, e.g. "Convertir en JPEG".
    public var label: String {
        switch self {
        case .airDrop: return "AirDrop"
        case .mail: return "Mail"
        case .messages: return "Messages"
        case .zip: return "Créer un ZIP"
        case .resize(let side): return "Redimensionner à \(side) px"
        case .convert(let format): return "Convertir en \(format.label)"
        case .compress(let level):
            switch level {
            case .light: return "Compresser légèrement"
            case .medium: return "Compresser"
            case .strong: return "Compresser fortement"
            }
        case .stitch(let direction):
            return direction == .vertical ? "Assembler en hauteur" : "Assembler en largeur"
        case .makePDF: return "Créer un PDF"
        case .removeMetadata: return "Retirer les métadonnées"
        case .extractText: return "Copier le texte des images"
        case .copyTo(let folder): return "Copier vers « \(folder.lastPathComponent) »"
        case .moveTo(let folder): return "Déplacer vers « \(folder.lastPathComponent) »"
        case .openWith(let app): return "Ouvrir avec \(app.applicationName)"
        }
    }
}

extension URL {
    /// Name of an app as the Finder shows it, e.g. "Aperçu" for Preview.app.
    var applicationName: String {
        let name = FileManager.default.displayName(atPath: path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }
}

/// What an action produced. Originals are only ever listed in `relocated` (explicit move or rename).
public struct ActionOutcome: Equatable, Sendable {
    public var createdFiles: [URL] = []
    public var text: String?
    public var relocated: [URL: URL] = [:]
    public var copiedCount = 0
    public var failures: [String] = []
    /// Sources whose result was created. The others (failed, or not concerned by the action) must stay on their shelf.
    public var processed: Set<URL> = []
    /// Animations and documents with several pages, of which only the first picture was used.
    public var firstPictureOnly: [String] = []

    public init() {}
}

public enum ActionError: LocalizedError, Equatable {
    case nothingToDo
    case unreadable(String)
    case writeFailed(String)
    case tooLarge
    case insideItself(String)
    case zipFailed
    case invalidName(String)
    case nameTaken(String)

    public var errorDescription: String? {
        switch self {
        case .nothingToDo: return "Aucun fichier de cette étagère ne convient à cette action."
        case .unreadable(let name): return "« \(name) » est illisible ou n'est plus à sa place."
        case .writeFailed(let name): return "Impossible d'écrire « \(name) »."
        case .tooLarge: return "L'image finale serait trop grande. Essaie avec moins d'images."
        case .insideItself(let name): return "« \(name) » ne peut pas aller à l'intérieur de lui-même."
        case .zipFailed: return "Le ZIP n'a pas pu être créé."
        case .invalidName(let name): return "« \(name) » n'est pas un nom valide."
        case .nameTaken(let name): return "Un fichier s'appelle déjà « \(name) »."
        }
    }
}
