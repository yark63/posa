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

    private static let severalPictureTypes: Set<String> = [
        "com.compuserve.gif", "public.png", "org.webmproject.webp", "public.tiff", "public.heic", "public.heics", "public.heif"
    ]

    /// Frames of an animation or pages of a document. Always 1 for the other formats: a camera file or an icon also holds
    /// several pictures, but they are versions of the same one.
    static func pictureCount(of url: URL) -> Int {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let type = CGImageSourceGetType(source) as String?, severalPictureTypes.contains(type) else { return 1 }
        return CGImageSourceGetCount(source)
    }

    private static let maxStitchSide = 30_000
    private static let maxStitchPixels: Int64 = 250_000_000

    private struct ImageHeader {
        let width: Int
        let height: Int
        let hasAlpha: Bool
    }

    private static func readHeader(of url: URL) throws -> ImageHeader {
        let source = try openSource(url)
        let info = metadata(of: source)
        guard let rawW = info[kCGImagePropertyPixelWidth] as? Double,
              let rawH = info[kCGImagePropertyPixelHeight] as? Double,
              rawW > 0, rawH > 0 else {
            throw ActionError.unreadable(url.lastPathComponent)
        }
        let isTurned = (info[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
        let width = Int((isTurned ? rawH : rawW).rounded())
        let height = Int((isTurned ? rawW : rawH).rounded())
        let hasAlpha = (info[kCGImagePropertyHasAlpha] as? Bool) ?? false
        return ImageHeader(width: max(1, width), height: max(1, height), hasAlpha: hasAlpha)
    }

    /// Computes output geometry from headers alone so oversized stitches are rejected before decoding any pixels.
    static func stitchGeometry(
        for headers: [(width: Int, height: Int)],
        direction: StitchDirection
    ) throws -> (width: Int, height: Int, tileSizes: [(width: Int, height: Int)]) {
        guard headers.count > 1 else { throw ActionError.nothingToDo }
        let common = headers.map { direction == .vertical ? $0.width : $0.height }.min() ?? 1
        let sizes = headers.map { header -> (width: Int, height: Int) in
            let ratio = Double(common) / Double(direction == .vertical ? header.width : header.height)
            return direction == .vertical
                ? (common, max(1, Int((Double(header.height) * ratio).rounded())))
                : (max(1, Int((Double(header.width) * ratio).rounded())), common)
        }
        let width = direction == .vertical ? common : sizes.map(\.width).reduce(0, +)
        let height = direction == .vertical ? sizes.map(\.height).reduce(0, +) : common
        guard max(width, height) <= maxStitchSide,
              Int64(width) * Int64(height) <= maxStitchPixels else {
            throw ActionError.tooLarge
        }
        return (width, height, sizes)
    }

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

        // Lossless copy avoids re-compressing JPEG/HEIC; PNG is already lossless and ImageIO's copy can leave raw tEXt/iTXt chunks behind.
        if let type = CGImageSourceGetType(source),
           type as String != ImageFormat.png.typeIdentifier,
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
        let privateDicts: [CFString] = [
            kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary, kCGImagePropertyExifAuxDictionary,
            kCGImagePropertyMakerAppleDictionary, kCGImagePropertyMakerCanonDictionary, kCGImagePropertyMakerNikonDictionary,
            kCGImagePropertyMakerMinoltaDictionary, kCGImagePropertyMakerFujiDictionary,
            kCGImagePropertyMakerOlympusDictionary, kCGImagePropertyMakerPentaxDictionary
        ]
        if privateDicts.contains(where: { found[$0] != nil }) { return true }

        let tiff = found[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let privateTIFF: [CFString] = [
            kCGImagePropertyTIFFMake, kCGImagePropertyTIFFModel, kCGImagePropertyTIFFArtist, kCGImagePropertyTIFFDateTime,
            kCGImagePropertyTIFFSoftware, kCGImagePropertyTIFFHostComputer, kCGImagePropertyTIFFCopyright,
            kCGImagePropertyTIFFImageDescription
        ]
        if privateTIFF.contains(where: { tiff[$0] != nil }) { return true }

        let exif = found[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let privateExif: [CFString] = [
            kCGImagePropertyExifDateTimeOriginal, kCGImagePropertyExifDateTimeDigitized,
            kCGImagePropertyExifSubsecTimeOriginal, kCGImagePropertyExifSubsecTimeDigitized,
            kCGImagePropertyExifBodySerialNumber, kCGImagePropertyExifCameraOwnerName,
            kCGImagePropertyExifLensMake, kCGImagePropertyExifLensModel, kCGImagePropertyExifLensSerialNumber,
            kCGImagePropertyExifImageUniqueID, kCGImagePropertyExifUserComment, kCGImagePropertyExifMakerNote
        ]
        if privateExif.contains(where: { exif[$0] != nil }) { return true }

        let png = found[kCGImagePropertyPNGDictionary] as? [CFString: Any] ?? [:]
        let privatePNG: [CFString] = [
            kCGImagePropertyPNGAuthor, kCGImagePropertyPNGComment, kCGImagePropertyPNGCopyright,
            kCGImagePropertyPNGCreationTime, kCGImagePropertyPNGDescription, kCGImagePropertyPNGSoftware,
            kCGImagePropertyPNGTitle
        ]
        if privatePNG.contains(where: { png[$0] != nil }) { return true }

        if let xmp = CGImageSourceCopyMetadataAtIndex(source, 0, nil),
           let tags = CGImageMetadataCopyTags(xmp) as? [CGImageMetadataTag] {
            let privatePrefixes: Set<String> = ["dc", "xmp", "photoshop", "Iptc4xmpCore", "Iptc4xmpExt", "aux", "crs", "exifEX"]
            let hasPrivateTag = tags.contains { tag in
                guard let prefix = CGImageMetadataTagCopyPrefix(tag) as String? else { return false }
                return privatePrefixes.contains(prefix)
            }
            if hasPrivateTag { return true }
        }
        return false
    }

    // MARK: - Several files in, one file out

    static func stitch(_ urls: [URL], direction: StitchDirection, in folder: URL) throws -> URL {
        guard urls.count > 1 else { throw ActionError.nothingToDo }
        let headers = try urls.map(readHeader(of:))
        let geometry = try stitchGeometry(
            for: headers.map { ($0.width, $0.height) },
            direction: direction
        )
        let hasAlpha = headers.contains(where: \.hasAlpha)

        var context: CGContext?
        var offset = 0
        for (url, size) in zip(urls, geometry.tileSizes) {
            try autoreleasepool {
                let image = try uprightImage(url)
                if context == nil {
                    let space = image.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil }
                        ?? CGColorSpace(name: CGColorSpace.sRGB)!
                    guard let created = CGContext(
                        data: nil,
                        width: geometry.width,
                        height: geometry.height,
                        bitsPerComponent: 8,
                        bytesPerRow: 0,
                        space: space,
                        bitmapInfo: (hasAlpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue
                    ) else { throw ActionError.tooLarge }
                    created.interpolationQuality = .high
                    context = created
                }
                guard let ctx = context else { throw ActionError.tooLarge }
                // Core Graphics counts from the bottom: the first image must end up on top
                let origin = direction == .vertical
                    ? CGPoint(x: 0, y: geometry.height - offset - size.height)
                    : CGPoint(x: offset, y: 0)
                ctx.draw(image, in: CGRect(origin: origin, size: CGSize(width: size.width, height: size.height)))
                offset += direction == .vertical ? size.height : size.width
            }
        }
        guard let result = context?.makeImage() else { throw ActionError.tooLarge }
        let format: ImageFormat = hasAlpha ? .png : .jpeg
        return try write(
            result, type: format.typeIdentifier, properties: [:], quality: 0.92,
            to: FilePlacement.freeURL(in: folder, stem: "Assemblage", ext: format.fileExtension)
        )
    }

    /// One page per image, long side as an A4 sheet, keeping opaque photos JPEG-compressed inside the PDF.
    static func makePDF(_ urls: [URL], in folder: URL) throws -> URL {
        guard !urls.isEmpty else { throw ActionError.nothingToDo }
        let target = FilePlacement.freeURL(in: folder, stem: urls.count == 1 ? urls[0].stem : "Images", ext: "pdf")
        guard let context = CGContext(target as CFURL, mediaBox: nil, nil) else {
            throw ActionError.writeFailed(target.lastPathComponent)
        }
        do {
            for url in urls {
                try autoreleasepool {
                    let image = try pdfDrawableImage(from: url)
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

    /// Returns a JPEG-backed `CGImage` for opaque images so `CGPDFContext` embeds compressed `/DCTDecode` streams
    /// instead of raw uncompressed bitmaps (~10x smaller PDFs). Transparent images keep their alpha channel.
    /// Always re-encoded, even from a JPEG: the original bytes would carry GPS and camera details into the PDF.
    private static func pdfDrawableImage(from url: URL) throws -> CGImage {
        let image = try uprightImage(url)
        guard !image.hasTransparency else { return image }

        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, ImageFormat.jpeg.typeIdentifier as CFString, 1, nil) else {
            return image
        }
        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.92,
            kCGImageDestinationBackgroundColor: CGColor(gray: 1, alpha: 1)
        ]
        CGImageDestinationAddImage(dest, image, options as CFDictionary)
        guard CGImageDestinationFinalize(dest),
              let provider = CGDataProvider(data: data as CFData),
              let compressed = CGImage(
                  jpegDataProviderSource: provider,
                  decode: nil,
                  shouldInterpolate: true,
                  intent: .defaultIntent
              ) else {
            return image
        }
        return compressed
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
