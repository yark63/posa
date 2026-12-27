import AppKit
import Testing
@testable import PosaCore

@MainActor
struct PosaMarkTests {
    @Test func outlinesFillTheirFrame() {
        let letter = PosaMark.path(PosaMark.letter).bounds, file = PosaMark.path(PosaMark.file).bounds
        #expect(letter == PosaMark.bounds)
        #expect(file == NSRect(x: 59, y: 68, width: 27, height: 27))
        #expect(PosaMark.bounds.width / PosaMark.bounds.height == 0.8)
    }

    @Test func menuBarImageIsAnUprightTemplateWithAPalerFile() throws {
        let image = PosaMark.menuBarImage(height: 90)
        #expect(image.isTemplate)
        let bitmap = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let scale = CGFloat(bitmap.pixelsWide) / 72
        func alpha(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
            bitmap.colorAt(x: Int(x * scale), y: Int(y * scale))?.alphaComponent ?? -1
        }
        #expect(alpha(36, 20) == 1)                    // bowl of the P, at the top
        #expect(alpha(15, 80) == 1)                    // its leg
        #expect(abs(alpha(58, 76) - 0.5) < 0.02)       // the file, bottom right
        #expect(alpha(40, 80) == 0)                    // the gap between them
    }

    @Test func everyChoiceHasAnImageAndPosaIsTheDefault() {
        let preferences = PreferencesStore(defaults: makeTestDefaults())
        #expect(preferences.menuBarIcon == .posa)
        for icon in MenuBarIcon.allCases { #expect(StatusBarController.image(for: icon) != nil) }
        preferences.menuBarIcon = .tray
        #expect(preferences.menuBarIcon == .tray)
    }
}
