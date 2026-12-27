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
            outcome.firstPictureOnly = severalPictures(Array(outcome.processed))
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
            case .zip:
                outcome.createdFiles = [try FilePlacement.zip(sources, in: folder)]
                outcome.processed = Set(sources)
            case .stitch, .makePDF:
                if case .stitch(let direction) = action {
                    outcome.createdFiles = [try ImageProcessor.stitch(sources, direction: direction, in: folder)]
                } else {
                    outcome.createdFiles = [try ImageProcessor.makePDF(sources, in: folder)]
                }
                outcome.processed = Set(sources)
                outcome.firstPictureOnly = severalPictures(sources)
            case .resize(let side):
                outcome.createdFiles = collectPictures(sources, into: &outcome) { try ImageProcessor.resize($0, maxSide: side, in: folder) }
            case .convert(let format):
                outcome.createdFiles = collectPictures(sources, into: &outcome) { try ImageProcessor.convert($0, to: format, in: folder) }
            case .compress(let level):
                outcome.createdFiles = collectPictures(sources, into: &outcome) { try ImageProcessor.compress($0, level: level, in: folder) }
            case .removeMetadata:
                outcome.createdFiles = collectPictures(sources, into: &outcome) { try ImageProcessor.removeMetadata($0, in: folder) }
            default: break
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        if outcome.createdFiles.isEmpty { try? FileManager.default.removeItem(at: folder) }
        return outcome
    }

    private static func severalPictures(_ urls: [URL]) -> [String] {
        urls.filter { ImageProcessor.pictureCount(of: $0) > 1 }.map(\.lastPathComponent).sorted()
    }

    /// One picture in, one out; notes those that lost pictures on the way.
    private static func collectPictures(
        _ urls: [URL], into outcome: inout ActionOutcome, _ work: (URL) throws -> URL
    ) -> [URL] {
        var shortened: [String] = []
        let results = collect(urls, into: &outcome) { url in
            let result = try work(url)
            if ImageProcessor.pictureCount(of: result) < ImageProcessor.pictureCount(of: url) { shortened.append(url.lastPathComponent) }
            return result
        }
        outcome.firstPictureOnly = shortened
        return results
    }

    private static func collect<T>(
        _ urls: [URL], into outcome: inout ActionOutcome, _ work: (URL) throws -> T
    ) -> [T] {
        var results: [T] = []
        for url in urls {
            autoreleasepool {
                do {
                    results.append(try work(url))
                    outcome.processed.insert(url)
                } catch {
                    outcome.failures.append(error.localizedDescription)
                }
            }
        }
        return results
    }
}
