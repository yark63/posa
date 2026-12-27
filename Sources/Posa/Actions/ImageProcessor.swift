import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Vision

/// Local image work built on ImageIO, Core Graphics and Vision. Reads originals, writes only new files.
enum ImageProcessor {
    /// Reads the header only, never the whole picture. Width and height are given as displayed.
    static func pixelSize(of url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Double, let height = info[kCGImagePropertyPixelHeight] as? Double else { return nil }
        let isTurned = (info[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
        return isTurned ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    private static let maxStitchSide = 30_000
    private static let maxStitchPixels = 250_000_000

    // MARK: - One file in, one file out

    static func convert(_ url: URL, to format: ImageFormat, in folder: URL) throws -> URL {
        let picture = try load(url)
        return try write(
            picture.image, type: format.typeIdentifier, properties: picture.properties, quality: 0.92,
            to: FilePlacement.freeURL(in: folder, stem: url.stem, ext: format.fileExtension)
        )
    }

    static func resize(_ url: URL, maxSide: Int, in folder: URL) throws -> URL {
        let source = try openSource(url)
        // Never upscales: ImageIO keeps smaller images at their own size
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxSide)
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw ActionError.unreadable(url.lastPathComponent)
        }
        var properties = metadata(of: source)
        properties[kCGImagePropertyOrientation] = 1 // the rotation is now baked into the pixels
        if var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            properties[kCGImagePropertyTIFFDictionary] = tiff
        }
        let output = keptFormat(of: source, image: image)
        return try write(
            image, type: output.typeIdentifier, properties: properties, quality: 0.9,
            to: FilePlacement.freeURL(in: folder, stem: "\(url.stem) \(maxSide)px", ext: output.fileExtension)
        )
    }

    static func compress(_ url: URL, level: CompressionLevel, in folder: URL) throws -> URL {
        let picture = try load(url)
        // Only JPEG and HEIC lose weight with quality; HEIC also keeps transparency
        let type = CGImageSourceGetType(picture.source) as String?
        let format: ImageFormat = type == ImageFormat.heic.typeIdentifier || picture.image.hasTransparency ? .heic : .jpeg
        return try write(
            picture.image, type: format.typeIdentifier, properties: picture.properties, quality: level.quality,
            to: FilePlacement.freeURL(in: folder, stem: "\(url.stem) compressé", ext: format.fileExtension)
        )
    }

    /// Drops location, camera, dates and captions. Lossless when ImageIO allows it, re-encoded otherwise.
    static func removeMetadata(_ url: URL, in folder: URL) throws -> URL {
        let source = try openSource(url)
        let orientation = metadata(of: source)[kCGImagePropertyOrientation] as? Int ?? 1
        let target = FilePlacement.freeURL(in: folder, stem: "\(url.stem) sans infos", ext: url.pathExtension)

        if let type = CGImageSourceGetType(source),
           let destination = CGImageDestinationCreateWithURL(target as CFURL, type, 1, nil) {
            let empty = CGImageMetadataCreateMutable()
            CGImageMetadataSetValueWithPath(empty, nil, "tiff:Orientation" as CFString, "\(orientation)" as CFString)
            let options: [CFString: Any] = [
                kCGImageDestinationMetadata: empty,
                kCGImageDestinationMergeMetadata: false
            ]
            if CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, nil),
               !hasPrivateMetadata(target) {
                return target
            }
            try? FileManager.default.removeItem(at: target)
        }

        let picture = try load(url)
        let format = keptFormat(of: source, image: picture.image)
        let output = try write(
            picture.image, type: format.typeIdentifier, properties: [kCGImagePropertyOrientation: orientation], quality: 0.95,
            to: FilePlacement.freeURL(in: folder, stem: "\(url.stem) sans infos", ext: format.fileExtension)
        )
        guard !hasPrivateMetadata(output) else {
            try? FileManager.default.removeItem(at: output)
            throw ActionError.writeFailed(output.lastPathComponent)
        }
        return output
    }

    static func hasPrivateMetadata(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return true }
        let found = metadata(of: source)
        if found[kCGImagePropertyGPSDictionary] != nil || found[kCGImagePropertyIPTCDictionary] != nil { return true }
        let tiff = found[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        if [kCGImagePropertyTIFFMake, kCGImagePropertyTIFFModel, kCGImagePropertyTIFFArtist, kCGImagePropertyTIFFDateTime]
            .contains(where: { tiff[$0] != nil }) { return true }
        let exif = found[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        return [kCGImagePropertyExifDateTimeOriginal, kCGImagePropertyExifBodySerialNumber,
                kCGImagePropertyExifCameraOwnerName, kCGImagePropertyExifLensModel, kCGImagePropertyExifUserComment]
            .contains { exif[$0] != nil }
    }

    // MARK: - Several files in, one file out

    static func stitch(_ urls: [URL], direction: StitchDirection, in folder: URL) throws -> URL {
        guard urls.count > 1 else { throw ActionError.nothingToDo }
        let images = try urls.map(uprightImage)
        // Everything is scaled down to the smallest image, never up
        let common = images.map { direction == .vertical ? $0.width : $0.height }.min() ?? 1
        let sizes = images.map { image -> (width: Int, height: Int) in
            let ratio = Double(common) / Double(direction == .vertical ? image.width : image.height)
            return direction == .vertical
                ? (common, max(1, Int((Double(image.height) * ratio).rounded())))
                : (max(1, Int((Double(image.width) * ratio).rounded())), common)
        }
        let width = direction == .vertical ? common : sizes.map(\.width).reduce(0, +)
        let height = direction == .vertical ? sizes.map(\.height).reduce(0, +) : common
        guard max(width, height) <= maxStitchSide, width * height <= maxStitchPixels else { throw ActionError.tooLarge }

        let space = images[0].colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil }
            ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let hasAlpha = images.contains(where: \.hasTransparency)
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: (hasAlpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue
        ) else { throw ActionError.tooLarge }
        context.interpolationQuality = .high

        var offset = 0
        for (image, size) in zip(images, sizes) {
            // Core Graphics counts from the bottom: the first image must end up on top
            let origin = direction == .vertical
                ? CGPoint(x: 0, y: height - offset - size.height)
                : CGPoint(x: offset, y: 0)
            context.draw(image, in: CGRect(origin: origin, size: CGSize(width: size.width, height: size.height)))
            offset += direction == .vertical ? size.height : size.width
        }
        guard let result = context.makeImage() else { throw ActionError.tooLarge }
        let format: ImageFormat = hasAlpha ? .png : .jpeg
        return try write(
            result, type: format.typeIdentifier, properties: [:], quality: 0.92,
            to: FilePlacement.freeURL(in: folder, stem: "Assemblage", ext: format.fileExtension)
        )
    }

    /// One page per image, long side as an A4 sheet, pixels kept at full resolution.
    static func makePDF(_ urls: [URL], in folder: URL) throws -> URL {
        guard !urls.isEmpty else { throw ActionError.nothingToDo }
        let target = FilePlacement.freeURL(in: folder, stem: urls.count == 1 ? urls[0].stem : "Images", ext: "pdf")
        guard let context = CGContext(target as CFURL, mediaBox: nil, nil) else {
            throw ActionError.writeFailed(target.lastPathComponent)
        }
        do {
            for url in urls {
                try autoreleasepool {
                    let image = try uprightImage(url)
                    let scale = 842.0 / Double(max(image.width, image.height))
                    var page = CGRect(x: 0, y: 0, width: Double(image.width) * scale, height: Double(image.height) * scale)
                    context.beginPage(mediaBox: &page)
                    context.draw(image, in: page)
                    context.endPage()
                }
            }
        } catch {
            context.closePDF()
            try? FileManager.default.removeItem(at: target)
            throw error
        }
        context.closePDF()
        return target
    }

    // MARK: - Text recognition (on device)

    static func recognizeText(in url: URL) throws -> String {
        let image = try uprightImage(url)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["fr-FR", "en-US"]
        request.automaticallyDetectsLanguage = true
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    // MARK: - Reading and writing

    private static func openSource(_ url: URL) throws -> CGImageSource {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else { throw ActionError.unreadable(url.lastPathComponent) }
        return source
    }

    private static func metadata(of source: CGImageSource) -> [CFString: Any] {
        CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
    }

    private static func load(_ url: URL) throws -> (source: CGImageSource, image: CGImage, properties: [CFString: Any]) {
        let source = try openSource(url)
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            throw ActionError.unreadable(url.lastPathComponent)
        }
        return (source, image, metadata(of: source))
    }

    /// Full-size pixels with the camera rotation applied.
    private static func uprightImage(_ url: URL) throws -> CGImage {
        let source = try openSource(url)
        let found = metadata(of: source)
        let side = max(found[kCGImagePropertyPixelWidth] as? Int ?? 0, found[kCGImagePropertyPixelHeight] as? Int ?? 0)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side > 0 ? side : maxStitchSide
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw ActionError.unreadable(url.lastPathComponent)
        }
        return image
    }

    private static func keptFormat(of source: CGImageSource, image: CGImage) -> ImageFormat {
        let type = CGImageSourceGetType(source) as String?
        return ImageFormat.allCases.first { $0.typeIdentifier == type } ?? (image.hasTransparency ? .png : .jpeg)
    }

    private static func write(
        _ image: CGImage, type: String, properties: [CFString: Any], quality: Double, to target: URL
    ) throws -> URL {
        guard let destination = CGImageDestinationCreateWithURL(target as CFURL, type as CFString, 1, nil) else {
            throw ActionError.writeFailed(target.lastPathComponent)
        }
        var options = properties
        options[kCGImageDestinationLossyCompressionQuality] = quality
        // JPEG has no transparency: white reads better than the default black
        options[kCGImageDestinationBackgroundColor] = CGColor(gray: 1, alpha: 1)
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: target)
            throw ActionError.writeFailed(target.lastPathComponent)
        }
        return target
    }
}

private extension CGImage {
    var hasTransparency: Bool {
        switch alphaInfo {
        case .first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly: return true
        default: return false
        }
    }
}

extension URL {
    /// File name without its extension.
    var stem: String { deletingPathExtension().lastPathComponent }
}
