import AppIntents
import Foundation
import PosaCore

// Actions offered in the Shortcuts app and Spotlight. They run inside Posa, with no permission needed.

struct NewShelfIntent: AppIntent {
    static let title: LocalizedStringResource = "Nouvelle étagère"
    static let description = IntentDescription("Ouvre une étagère vide.")

    @MainActor
    func perform() async throws -> some IntentResult {
        AppDelegate.shared?.perform(.newShelf)
        return .result()
    }
}

struct AddToShelfIntent: AppIntent {
    static let title: LocalizedStringResource = "Ajouter à l'étagère"
    static let description = IntentDescription("Pose des fichiers sur l'étagère.")

    @Parameter(title: "Fichiers", supportedTypeIdentifiers: ["public.item"])
    var files: [IntentFile]

    static var parameterSummary: some ParameterSummary { Summary("Poser \(\.$files) sur l'étagère") }

    @MainActor
    func perform() async throws -> some IntentResult {
        // A file produced by a previous step has no address of its own: Posa keeps a temporary copy
        AppDelegate.shared?.receive(files.map { file in
            file.fileURL.map(AppDelegate.IncomingFile.reference) ?? .data(file.data, name: file.filename)
        })
        return .result()
    }
}

struct ClipboardShelfIntent: AppIntent {
    static let title: LocalizedStringResource = "Presse-papiers vers l'étagère"
    static let description = IntentDescription("Pose le contenu du presse-papiers sur l'étagère.")

    @MainActor
    func perform() async throws -> some IntentResult {
        AppDelegate.shared?.perform(.clipboard)
        return .result()
    }
}

struct ReopenShelfIntent: AppIntent {
    static let title: LocalizedStringResource = "Rouvrir la dernière étagère"
    static let description = IntentDescription("Rouvre la dernière étagère fermée.")

    @MainActor
    func perform() async throws -> some IntentResult {
        AppDelegate.shared?.perform(.reopen)
        return .result()
    }
}

struct ShelfFilesIntent: AppIntent {
    static let title: LocalizedStringResource = "Obtenir les fichiers de l'étagère"
    static let description = IntentDescription("Donne les fichiers de l'étagère ouverte la plus récente.")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        let urls = AppDelegate.shared?.currentShelfFiles ?? []
        return .result(value: urls.map { IntentFile(fileURL: $0, filename: $0.lastPathComponent) })
    }
}
