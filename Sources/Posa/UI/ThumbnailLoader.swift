import AppKit
import Foundation
import QuickLookThumbnailing

/// Keeps a preview in its real proportions.
enum PreviewFit {
    /// Largest size with the picture's proportions inside `box`. Panoramas and long receipts are cropped
    /// past `maxStretch`, so they never become a thin line.
    static func size(of picture: CGSize, in box: CGSize, maxStretch: CGFloat = 2.2) -> CGSize {
        guard picture.width > 0, picture.height > 0 else { return box }
        let ratio = min(maxStretch, max(1 / maxStretch, picture.width / picture.height))
        let width = min(box.width, box.height * ratio)
        return CGSize(width: width.rounded(), height: (width / ratio).rounded())
    }

    static func rect(of picture: CGSize, in box: CGRect) -> CGRect {
        let size = size(of: picture, in: box.size)
        return CGRect(
            x: (box.midX - size.width / 2).rounded(), y: (box.midY - size.height / 2).rounded(),
            width: size.width, height: size.height
        )
    }
}

/// Lazy, bounded Quick Look thumbnail loader.
/// Releases cached images immediately when shelves close so idle RAM stays ~10-20 MB.
@MainActor
public final class ThumbnailLoader {
    public static let shared = ThumbnailLoader()

    private var cache: [String: (image: NSImage, isPreview: Bool)] = [:]
    /// Room for pictures that fill a square, so their short side stays sharp.
    private static let oversampling: CGFloat = 1.6
    private let maxCacheEntries = 64

    private init() {}

    /// Instantly returns a cached thumbnail or lightweight fallback icon, then asynchronously delivers
    /// a crisp Quick Look preview if the item is backed by a file.
    public func loadThumbnail(
        for item: ShelfItem,
        pointSize: CGSize,
        scale: CGFloat,
        completion: @escaping @MainActor (_ image: NSImage, _ isPreview: Bool) -> Void
    ) {
        let pixelKey = Self.cacheKey(for: item, pointSize: pointSize, scale: scale)
        if let cached = cache[pixelKey] {
            completion(cached.image, cached.isPreview)
            return
        }

        // Immediate lightweight placeholder (zero disk I/O for content)
        let placeholder = fallbackIcon(for: item, pointSize: pointSize)
        completion(placeholder, false)

        guard let fileURL = item.fileURL else {
            storeInCache(placeholder, key: pixelKey)
            return
        }

        // Skip QLThumbnailGenerator for plain directories so folders render sharp native macOS icons immediately
        if item.isDirectory {
            storeInCache(placeholder, key: pixelKey)
            return
        }

        let request = QLThumbnailGenerator.Request(
            fileAt: fileURL,
            size: CGSize(width: pointSize.width * Self.oversampling, height: pointSize.height * Self.oversampling),
            scale: max(1.0, scale),
            representationTypes: .thumbnail
        )
        request.iconMode = false

        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] representation, _ in
            guard let cgImage = representation?.cgImage else { return }
            // `.zero` keeps the real proportions of the picture
            let image = NSImage(cgImage: cgImage, size: .zero)
            Task { @MainActor [weak self] in
                self?.storeInCache(image, isPreview: true, key: pixelKey)
                completion(image, true)
            }
        }
    }

    /// Carries the date and size of the file: once edited, it gets a new preview.
    nonisolated static func cacheKey(for item: ShelfItem, pointSize: CGSize, scale: CGFloat) -> String {
        var version = ""
        if let path = item.fileURL?.path, let values = try? FileManager.default.attributesOfItem(atPath: path) {
            let date = (values[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
            version = "#\(date)-\((values[.size] as? NSNumber)?.int64Value ?? 0)"
        }
        return "\(item.dedupKey)\(version)@\(Int(pointSize.width))x\(Int(pointSize.height))@\(Int(scale))"
    }

    /// Purges all cached thumbnails when no shelves remain open.
    public func purgeCache() {
        cache.removeAll(keepingCapacity: false)
    }

    private func storeInCache(_ image: NSImage, isPreview: Bool = false, key: String) {
        if cache.count >= maxCacheEntries {
            cache.removeAll(keepingCapacity: false)
        }
        cache[key] = (image, isPreview)
    }

    private func fallbackIcon(for item: ShelfItem, pointSize: CGSize) -> NSImage {
        let image: NSImage
        switch item.kind {
        case .file(let url, _, _):
            image = NSWorkspace.shared.icon(forFile: url.path)
        case .webURL:
            image = NSImage(systemSymbolName: "globe", accessibilityDescription: "Lien web")
                ?? NSImage(named: NSImage.networkName)
                ?? NSImage()
        case .text:
            image = NSImage(systemSymbolName: "doc.text", accessibilityDescription: "Texte")
                ?? NSImage()
        }
        image.size = pointSize
        return image
    }
}
