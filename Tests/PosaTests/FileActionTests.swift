import AppKit
import ImageIO
import PDFKit
import Testing
@testable import PosaCore

@Suite("File actions")
struct FileActionTests {
    /// Fresh folder, removed at the end of each test.
    private func withFolder(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("posa-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder)
    }

    private func write(_ text: String, _ name: String, in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func image(
        _ name: String, _ width: Int, _ height: Int, in folder: URL, type: String = "public.jpeg",
        gray: CGFloat = 0.5, alpha: Bool = false, properties: [CFString: Any] = [:], text: String? = nil
    ) throws -> URL {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: (alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue
        ))
        if !alpha {
            context.setFillColor(CGColor(gray: gray, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        if let text {
            let line = CTLineCreateWithAttributedString(NSAttributedString(
                string: text, attributes: [.font: NSFont.systemFont(ofSize: 60), .foregroundColor: NSColor.black]
            ))
            context.textPosition = CGPoint(x: 40, y: CGFloat(height) / 2)
            CTLineDraw(line, context)
        }
        let url = folder.appendingPathComponent(name)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), properties as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    private func info(_ url: URL) throws -> (type: String, width: Int, height: Int, all: [CFString: Any]) {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let all = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        return (CGImageSourceGetType(source)! as String, all[kCGImagePropertyPixelWidth] as! Int, all[kCGImagePropertyPixelHeight] as! Int, all)
    }

    @Test("Copy and move never overwrite, and a move reports the new place")
    func placesWithoutOverwriting() throws {
        try withFolder { root in
            let target = root.appendingPathComponent("cible")
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            let note = try write("nouveau", "note.txt", in: root)
            _ = try write("ancien", "note.txt", in: target)
            let missing = root.appendingPathComponent("absent.txt")

            let copy = try FileActionRunner.run(.copyTo(folder: target), on: [note, missing], workspace: root)
            #expect(copy.copiedCount == 1 && copy.failures.count == 1)
            #expect(try String(contentsOf: target.appendingPathComponent("note.txt"), encoding: .utf8) == "ancien")
            #expect(try String(contentsOf: target.appendingPathComponent("note 2.txt"), encoding: .utf8) == "nouveau")
            #expect(FilePlacement.exists(note))

            let move = try FileActionRunner.run(.moveTo(folder: target), on: [note], workspace: root)
            #expect(move.relocated[note]?.lastPathComponent == "note 3.txt")
            #expect(!FilePlacement.exists(note))
        }
    }

    @Test("A folder can never be copied or moved into itself")
    func refusesSelfNesting() throws {
        try withFolder { root in
            let parent = root.appendingPathComponent("parent"), child = parent.appendingPathComponent("enfant")
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
            for action in [FileAction.copyTo(folder: child), .moveTo(folder: child), .moveTo(folder: parent)] {
                let outcome = try FileActionRunner.run(action, on: [parent], workspace: root)
                #expect(outcome.failures.count == 1 && outcome.relocated.isEmpty && outcome.copiedCount == 0)
            }
            #expect(FilePlacement.exists(child))
        }
    }

    @Test("The ZIP holds every file, even two with the same name, and leaves originals alone")
    func zips() throws {
        try withFolder { root in
            let other = root.appendingPathComponent("été")
            try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
            let first = try write("un", "a.txt", in: root), second = try write("deux", "a.txt", in: other)
            let outcome = try FileActionRunner.run(.zip, on: [first, second, other], workspace: root.appendingPathComponent("sortie"))
            let zip = try #require(outcome.createdFiles.first)
            #expect(zip.lastPathComponent == "Archive.zip")

            let unpacked = root.appendingPathComponent("dezip")
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            process.arguments = ["-x", "-k", zip.path, unpacked.path]
            try process.run(); process.waitUntilExit()
            #expect(try String(contentsOf: unpacked.appendingPathComponent("a.txt"), encoding: .utf8) == "un")
            #expect(try String(contentsOf: unpacked.appendingPathComponent("a 2.txt"), encoding: .utf8) == "deux")
            #expect(FilePlacement.exists(unpacked.appendingPathComponent("été/a.txt")))
            #expect(FilePlacement.exists(first) && FilePlacement.exists(second))
            // No leftover gathering folder next to the ZIP
            #expect(try FileManager.default.contentsOfDirectory(atPath: zip.deletingLastPathComponent().path) == ["Archive.zip"])
        }
    }

    @Test("Resizes with the camera rotation applied, never upscales, keeps the camera data")
    func resizes() throws {
        try withFolder { root in
            let photo = try image("photo.jpg", 400, 200, in: root, properties: [
                kCGImagePropertyOrientation: 6,
                kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Boitier", kCGImagePropertyTIFFOrientation: 6]
            ])
            let small = try image("petite.png", 50, 40, in: root, type: "public.png")
            let result = try FileActionRunner.run(.resize(maxSide: 100), on: [photo, small, root], workspace: root)
            #expect(result.createdFiles.map(\.lastPathComponent) == ["photo 100px.jpg", "petite 100px.png"])
            let a = try info(result.createdFiles[0]), b = try info(result.createdFiles[1])
            #expect(a.width == 50 && a.height == 100) // portrait once rotated
            #expect((a.all[kCGImagePropertyOrientation] as? Int ?? 1) == 1)
            #expect((a.all[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] as? String == "Boitier")
            #expect(b.width == 50 && b.height == 40)
        }
    }

    @Test("Converts to every format and compresses")
    func convertsAndCompresses() throws {
        try withFolder { root in
            let png = try image("logo.png", 120, 80, in: root, type: "public.png", alpha: true)
            for format in ImageFormat.allCases {
                let result = try FileActionRunner.run(.convert(format), on: [png], workspace: root)
                let file = try #require(result.createdFiles.first)
                #expect(try info(file).type == format.typeIdentifier)
                #expect(file.lastPathComponent == "logo.\(format.fileExtension)")
            }
            let noise = try image("photo.jpg", 900, 900, in: root, text: "Beaucoup de détails")
            let sizes = try [CompressionLevel.light, .strong].map { level -> Int in
                let file = try #require(try FileActionRunner.run(.compress(level), on: [noise], workspace: root).createdFiles.first)
                return try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            }
            #expect(sizes[1] < sizes[0])
            let transparent = try FileActionRunner.run(.compress(.medium), on: [png], workspace: root)
            #expect(try info(try #require(transparent.createdFiles.first)).type == "public.heic")
        }
    }

    @Test("Removing metadata really drops location, camera, date and captions", arguments: ["public.jpeg", "public.png", "public.heic", "public.tiff"])
    func removesMetadata(type: String) throws {
        try withFolder { root in
            let photo = try image("photo.img", 64, 32, in: root, type: type, properties: [
                kCGImagePropertyOrientation: 6,
                kCGImagePropertyGPSDictionary: [
                    kCGImagePropertyGPSLatitude: 45.5, kCGImagePropertyGPSLatitudeRef: "N",
                    kCGImagePropertyGPSLongitude: 73.5, kCGImagePropertyGPSLongitudeRef: "W"
                ],
                kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Boitier", kCGImagePropertyTIFFArtist: "Moi"],
                kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:12:26 10:00:00"],
                kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCCaptionAbstract: "secret"]
            ])
            #expect(ImageProcessor.hasPrivateMetadata(photo))
            let output = try ImageProcessor.removeMetadata(photo, in: root)
            #expect(!ImageProcessor.hasPrivateMetadata(output))
            let raw = try Data(contentsOf: output)
            for word in ["Boitier", "secret", "2026:12:26"] { #expect(raw.range(of: Data(word.utf8)) == nil) }
            #expect(try info(output).all[kCGImagePropertyOrientation] as? Int == 6)
            #expect(ImageProcessor.hasPrivateMetadata(photo)) // the original is untouched
        }
    }

    @Test("Removing metadata also detects and strips PNG text, software, digitized date and lens serial")
    func removesExtendedPrivateMetadata() throws {
        try withFolder { root in
            let png = try image("note.png", 64, 32, in: root, type: "public.png", properties: [
                kCGImagePropertyPNGDictionary: [
                    kCGImagePropertyPNGAuthor: "Alice",
                    kCGImagePropertyPNGSoftware: "MonApp 1.0",
                    kCGImagePropertyPNGDescription: "confidentiel"
                ]
            ])
            #expect(ImageProcessor.hasPrivateMetadata(png))
            let cleanedPNG = try ImageProcessor.removeMetadata(png, in: root)
            #expect(!ImageProcessor.hasPrivateMetadata(cleanedPNG))
            let rawPNG = try Data(contentsOf: cleanedPNG)
            for word in ["Alice", "MonApp", "confidentiel"] { #expect(rawPNG.range(of: Data(word.utf8)) == nil) }

            let jpg = try image("appareil.jpg", 64, 32, in: root, type: "public.jpeg", properties: [
                kCGImagePropertyTIFFDictionary: [
                    kCGImagePropertyTIFFSoftware: "CapturePro",
                    kCGImagePropertyTIFFHostComputer: "Mac-Pro-Perso"
                ],
                kCGImagePropertyExifDictionary: [
                    kCGImagePropertyExifDateTimeDigitized: "2026:12:26 11:00:00",
                    kCGImagePropertyExifLensSerialNumber: "SN-998877"
                ]
            ])
            #expect(ImageProcessor.hasPrivateMetadata(jpg))
            let cleanedJPG = try ImageProcessor.removeMetadata(jpg, in: root)
            #expect(!ImageProcessor.hasPrivateMetadata(cleanedJPG))
            let rawJPG = try Data(contentsOf: cleanedJPG)
            for word in ["CapturePro", "Mac-Pro-Perso", "2026:12:26", "SN-998877"] {
                #expect(rawJPG.range(of: Data(word.utf8)) == nil)
            }
        }
    }

    @Test("Stitches in order without upscaling, and makes a PDF with one page per image")
    func stitchesAndMakesPDF() throws {
        try withFolder { root in
            let dark = try image("a.png", 100, 100, in: root, type: "public.png", gray: 0)
            let light = try image("b.png", 200, 100, in: root, type: "public.png", gray: 1)
            let tall = try #require(try FileActionRunner.run(.stitch(.vertical), on: [dark, light], workspace: root).createdFiles.first)
            let wide = try #require(try FileActionRunner.run(.stitch(.horizontal), on: [dark, light], workspace: root).createdFiles.first)
            #expect(try info(tall).width == 100 && info(tall).height == 150)
            #expect(try info(wide).width == 300 && info(wide).height == 100)
            let bitmap = try #require(NSBitmapImageRep(data: Data(contentsOf: tall)))
            #expect(try #require(bitmap.colorAt(x: 50, y: 10)).redComponent < 0.1) // first image on top

            let pdf = try #require(try FileActionRunner.run(.makePDF, on: [dark, light], workspace: root).createdFiles.first)
            let document = try #require(PDFDocument(url: pdf))
            #expect(document.pageCount == 2)
            #expect(document.page(at: 1)?.bounds(for: .mediaBox).size == CGSize(width: 842, height: 421))
            #expect(throws: ActionError.nothingToDo) { try FileActionRunner.run(.stitch(.vertical), on: [dark], workspace: root) }
        }
    }

    @Test("Stitch pre-validates dimensions before decoding and PDF keeps JPEG photos compressed")
    func stitchPreValidatesAndPDFCompressesPhotos() throws {
        // Header geometry check rejects huge total dimensions immediately without decoding bitmaps
        let huge = Array(repeating: (width: 10_000, height: 10_000), count: 4)
        #expect(throws: ActionError.tooLarge) {
            try ImageProcessor.stitchGeometry(for: huge, direction: .vertical)
        }

        try withFolder { root in
            // Detailed 1200x900 photo: raw uncompressed RGB would be ~3.2 MB, JPEG is tiny
            let photo = try image("paysage.jpg", 1200, 900, in: root, type: "public.jpeg", text: "Posa PDF test 1234567890")
            let jpgBytes = try photo.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            let pdf = try ImageProcessor.makePDF([photo], in: root)
            let pdfBytes = try pdf.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            let doc = try #require(PDFDocument(url: pdf))
            #expect(doc.pageCount == 1)
            // With DCTDecode passthrough, the PDF stays close to the JPEG size instead of ~10x raw RGB
            #expect(pdfBytes < max(jpgBytes * 2, jpgBytes + 16_384))
            #expect(pdfBytes < 500_000)
        }
    }

    @Test("A PDF made from a photo carries no place, camera or comment")
    func pdfLeavesPrivateDetailsOut() throws {
        try withFolder { root in
            let photo = try image("photo.jpg", 400, 300, in: root, properties: [
                kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 45.7, kCGImagePropertyGPSLatitudeRef: "N"],
                kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "POSACAMERA"],
                kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "POSACOMMENT"]
            ])
            #expect(try Data(contentsOf: photo).range(of: Data("POSACAMERA".utf8)) != nil)
            let pdf = try Data(contentsOf: ImageProcessor.makePDF([photo], in: root))
            #expect(pdf.range(of: Data("DCTDecode".utf8)) != nil)
            for secret in ["POSACAMERA", "POSACOMMENT"] { #expect(pdf.range(of: Data(secret.utf8)) == nil) }

            // Every picture embedded in the PDF is checked for a place, whatever its encoding
            var start = pdf.startIndex
            while let found = pdf.range(of: Data([0xFF, 0xD8, 0xFF]), in: start..<pdf.endIndex) {
                let source = try #require(CGImageSourceCreateWithData(pdf[found.lowerBound...] as CFData, nil))
                let details = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
                #expect(details?[kCGImagePropertyPixelWidth] != nil && details?[kCGImagePropertyGPSDictionary] == nil)
                start = found.upperBound
            }
            #expect(start > pdf.startIndex)
        }
    }

    @Test("Reads text in an image, on device")
    func readsText() throws {
        try withFolder { root in
            let sign = try image("panneau.png", 900, 300, in: root, type: "public.png", gray: 1, text: "Bonjour Posa 2026")
            let outcome = try FileActionRunner.run(.extractText, on: [sign], workspace: root)
            #expect(outcome.text?.contains("Posa 2026") == true)
        }
    }

    @Test("Batch rename: numbers, swaps, refuses clashes and invalid names without touching anything")
    func renames() throws {
        try withFolder { root in
            let urls = try ["b.txt", "a.jpg"].map { try write($0, $0, in: root) }
            #expect(BatchRename.number(base: "Vacances", start: 9).newNames(for: urls) == ["Vacances 09.txt", "Vacances 10.jpg"])
            #expect(BatchRename.affix(prefix: "x-", suffix: "-v2").newNames(for: urls) == ["x-b-v2.txt", "x-a-v2.jpg"])

            let one = try write("un", "1.txt", in: root), two = try write("deux", "2.txt", in: root)
            _ = try BatchRename.number(base: "", start: 1).apply(to: [two, one]) // 2 -> 1 and 1 -> 2
            #expect(try String(contentsOf: one, encoding: .utf8) == "deux")
            #expect(try String(contentsOf: two, encoding: .utf8) == "un")

            #expect(throws: ActionError.nameTaken("2.txt")) { try BatchRename.replace(find: "b", with: "2").apply(to: [urls[0]]) }
            #expect(throws: ActionError.invalidName("../b.txt")) { try BatchRename.affix(prefix: "../", suffix: "").apply(to: [urls[0]]) }
            #expect(throws: ActionError.nameTaken("x.txt")) { try BatchRename.replace(find: "1", with: "x").apply(to: [one, try write("", "x.txt", in: root)]) }
            #expect(FilePlacement.exists(urls[0]) && FilePlacement.exists(one))
            let left = try FileManager.default.contentsOfDirectory(atPath: root.path)
            #expect(!left.contains { $0.hasPrefix(".posa-") })
        }
    }
}
