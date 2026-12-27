import AppKit

/// Posa's sign: a solid P with its file set in the hollow. Same outlines as `design/logo/signe.svg`.
@MainActor
public enum PosaMark {
    /// Frame of the sign in its own drawing, top left origin.
    static let bounds = NSRect(x: 14, y: 5, width: 72, height: 90)

    static let letter = """
        M14.00 32.52C14.00 24.59 14.00 20.63 15.35 16.37C17.04 11.71 20.71 8.04 25.37 6.35C29.63 5.00 33.59 5.00 41.52 5.00 \
        L58.48 5.00C66.41 5.00 70.37 5.00 74.63 6.35C79.29 8.04 82.96 11.71 84.65 16.37C86.00 20.63 86.00 24.59 86.00 32.52 \
        L86.00 40.00C86.00 49.94 77.94 58.00 68.00 58.00L67.50 58.00C57.28 58.00 49.00 66.28 49.00 76.50L49.00 82.77 \
        C49.00 86.29 49.00 88.05 48.40 89.95C47.65 92.02 46.02 93.65 43.95 94.40C42.05 95.00 40.29 95.00 36.77 95.00L26.23 95.00 \
        C22.71 95.00 20.95 95.00 19.05 94.40C16.98 93.65 15.35 92.02 14.60 89.95C14.00 88.05 14.00 86.29 14.00 82.77Z
        """

    static let file = """
        M59.00 80.99C59.00 77.25 59.00 75.38 59.64 73.37C60.44 71.17 62.17 69.44 64.37 68.64C66.38 68.00 68.25 68.00 71.99 68.00 \
        L73.01 68.00C76.75 68.00 78.62 68.00 80.63 68.64C82.83 69.44 84.56 71.17 85.36 73.37C86.00 75.38 86.00 77.25 86.00 80.99 \
        L86.00 82.01C86.00 85.75 86.00 87.62 85.36 89.63C84.56 91.83 82.83 93.56 80.63 94.36C78.62 95.00 76.75 95.00 73.01 95.00 \
        L71.99 95.00C68.25 95.00 66.38 95.00 64.37 94.36C62.17 93.56 60.44 91.83 59.64 89.63C59.00 87.62 59.00 85.75 59.00 82.01Z
        """

    /// Monochrome template for the menu bar; the paler file keeps the P from reading as an R.
    public static func menuBarImage(height: CGFloat = Tokens.Layout.menuBarMarkHeight) -> NSImage {
        let scale = height / bounds.height
        let image = NSImage(size: NSSize(width: bounds.width * scale, height: height), flipped: true) { _ in
            let fit = NSAffineTransform()
            fit.scale(by: scale)
            fit.translateX(by: -bounds.minX, yBy: -bounds.minY)
            fit.concat()
            NSColor.black.setFill()
            path(letter).fill()
            NSColor.black.withAlphaComponent(Tokens.Layout.menuBarMarkFileOpacity).setFill()
            path(file).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Posa"
        return image
    }

    /// Reads the only commands the logo files use: M, L, C and Z, all absolute.
    nonisolated static func path(_ data: String) -> NSBezierPath {
        let path = NSBezierPath()
        let scanner = Scanner(string: data)
        func point() -> NSPoint {
            NSPoint(x: scanner.scanDouble() ?? 0, y: scanner.scanDouble() ?? 0)
        }
        while let command = scanner.scanCharacter() {
            switch command {
            case "M": path.move(to: point())
            case "L": path.line(to: point())
            case "C":
                let first = point(), second = point()
                path.curve(to: point(), controlPoint1: first, controlPoint2: second)
            case "Z": path.close()
            default: assertionFailure("Unexpected logo command \(command)")
            }
        }
        return path
    }
}
