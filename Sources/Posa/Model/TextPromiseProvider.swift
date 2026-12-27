import AppKit
import UniformTypeIdentifiers

/// A text snippet being dragged out: apps that take text receive the text itself (with its formatting when it
/// has one), and the Finder receives a file.
final class TextPromiseProvider: NSFilePromiseProvider, NSFilePromiseProviderDelegate, @unchecked Sendable {
    /// Lets another Posa shelf recognize its own snippets and keep them as text.
    static let marker = NSPasteboard.PasteboardType("dev.yark63.posa.text")

    private let text: String
    private let rtf: Data?
    private let fileName: String

    init(text: String, rtf: Data?, name: String) {
        self.text = text
        self.rtf = rtf
        let forbidden = CharacterSet(charactersIn: "/:").union(.controlCharacters).union(.newlines)
        let clean = name.components(separatedBy: forbidden).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " .…"))
        fileName = (clean.isEmpty ? "Note" : clean) + (rtf == nil ? ".txt" : ".rtf")
        super.init()
        fileType = (rtf == nil ? UTType.plainText : .rtf).identifier
        delegate = self
    }

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        (rtf == nil ? [.string] : [.rtf, .string]) + [Self.marker] + super.writableTypes(for: pasteboard)
    }

    override func writingOptions(
        forType type: NSPasteboard.PasteboardType, pasteboard: NSPasteboard
    ) -> NSPasteboard.WritingOptions {
        [.rtf, .string, Self.marker].contains(type) ? [] : super.writingOptions(forType: type, pasteboard: pasteboard)
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        switch type {
        case .rtf: return rtf
        case .string: return text
        case Self.marker: return ""
        default: return super.pasteboardPropertyList(forType: type)
        }
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String { fileName }

    func filePromiseProvider(
        _ provider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void
    ) {
        do {
            try (rtf ?? Data(text.utf8)).write(to: url, options: .withoutOverwriting)
            completionHandler(nil)
        } catch {
            completionHandler(error)
        }
    }
}
