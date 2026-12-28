import AppKit
import UniformTypeIdentifiers

/// "Posa" in the macOS share menu. Hands the shared content to Posa through a private pasteboard, then closes.
@objc(ShareViewController)
final class ShareViewController: NSViewController {
    override func loadView() { view = NSView(frame: NSRect(x: 0, y: 0, width: 1, height: 1)) }

    override func viewDidAppear() {
        super.viewDidAppear()
        Task { @MainActor in
            await handOver()
            extensionContext?.completeRequest(returningItems: nil)
        }
    }

    private func handOver() async {
        let inputs = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let providers = inputs.flatMap { $0.attachments ?? [] }
        var objects: [NSPasteboardWriting] = []
        for provider in providers {
            if let object = await Self.content(of: provider) { objects.append(object) }
        }
        if objects.isEmpty {
            // A selected text comes as the item's own content, without any attachment
            let text = inputs.compactMap { $0.attributedContentText?.string }.filter { !$0.isEmpty }.joined(separator: "\n")
            if !text.isEmpty { objects.append(text as NSString) }
        }
        guard !objects.isEmpty else { return }
        let board = NSPasteboard(name: .init("dev.yark63.posa.share"))
        board.clearContents()
        board.writeObjects(objects)
        NSWorkspace.shared.open(URL(string: "posa://shared")!)
    }

    private static func content(of provider: NSItemProvider) async -> NSPasteboardWriting? {
        for type in [UTType.fileURL, .url] where provider.hasItemConformingToTypeIdentifier(type.identifier) {
            let value = try? await provider.loadItem(forTypeIdentifier: type.identifier)
            if let url = value as? URL { return url as NSURL }
            if let data = value as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) { return url as NSURL }
        }
        if let image = await image(from: provider) { return image }
        if provider.canLoadObject(ofClass: NSString.self), let text = await text(from: provider) { return text as NSString }
        return nil
    }

    /// `loadObject` refuses a picture announced only as `public.image`, which is how macOS passes an `NSImage`:
    /// `loadItem` gives that object back, and the bytes or a file in the other cases.
    private static func image(from provider: NSItemProvider) async -> NSImage? {
        guard let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true }) else { return nil }
        let value = try? await provider.loadItem(forTypeIdentifier: type)
        if let data = value as? Data { return NSImage(data: data) }
        if let file = value as? URL { return NSImage(contentsOf: file) }
        return value as? NSImage
    }

    private static func text(from provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: String.self) { text, _ in continuation.resume(returning: text) }
        }
    }
}
