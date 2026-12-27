import Foundation
import UniformTypeIdentifiers

/// Runs the actions that work on files, away from the main thread.
/// Results go to a private temporary folder; originals change only with an explicit move.
public enum FileActionRunner {
    public static func isImage(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
    }

    public static func run(_ action: FileAction, on urls: [URL], workspace: URL) throws -> ActionOutcome {
        let sources = action.needsImages ? urls.filter(isImage) : urls
        guard !sources.isEmpty else { throw ActionError.nothingToDo }

        switch action {
        case .copyTo(let folder): return FilePlacement.place(sources, into: folder, moving: false)
        case .moveTo(let folder): return FilePlacement.place(sources, into: folder, moving: true)
        case .airDrop, .mail, .messages, .openWith: throw ActionError.nothingToDo // handled by the interface
        case .extractText:
            var outcome = ActionOutcome()
            let texts = collect(sources, into: &outcome) { try ImageProcessor.recognizeText(in: $0) }
            outcome.text = texts.filter { !$0.isEmpty }.joined(separator: "\n\n")
            return outcome
        case .zip, .resize, .convert, .compress, .stitch, .makePDF, .removeMetadata: break
        }

        // One folder per run, so results keep clean names
        let folder = workspace.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        var outcome = ActionOutcome()
        do {
            switch action {
            case .zip: outcome.createdFiles = [try FilePlacement.zip(sources, in: folder)]
            case .stitch(let direction): outcome.createdFiles = [try ImageProcessor.stitch(sources, direction: direction, in: folder)]
            case .makePDF: outcome.createdFiles = [try ImageProcessor.makePDF(sources, in: folder)]
            case .resize(let side):
                outcome.createdFiles = collect(sources, into: &outcome) { try ImageProcessor.resize($0, maxSide: side, in: folder) }
            case .convert(let format):
                outcome.createdFiles = collect(sources, into: &outcome) { try ImageProcessor.convert($0, to: format, in: folder) }
            case .compress(let level):
                outcome.createdFiles = collect(sources, into: &outcome) { try ImageProcessor.compress($0, level: level, in: folder) }
            case .removeMetadata:
                outcome.createdFiles = collect(sources, into: &outcome) { try ImageProcessor.removeMetadata($0, in: folder) }
            default: break
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        if outcome.createdFiles.isEmpty { try? FileManager.default.removeItem(at: folder) }
        return outcome
    }

    private static func collect<T>(
        _ urls: [URL], into outcome: inout ActionOutcome, _ work: (URL) throws -> T
    ) -> [T] {
        var results: [T] = []
        for url in urls {
            autoreleasepool {
                do { results.append(try work(url)) } catch { outcome.failures.append(error.localizedDescription) }
            }
        }
        return results
    }
}
