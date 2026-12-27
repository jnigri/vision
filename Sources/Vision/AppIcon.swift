import AppKit

/// The app icon, drawn in code: a camera lens on a dark tile.
enum AppIcon {
    static func renderIconSet(to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let suffix = scale == 2 ? "@2x" : ""
                try png(pixels: points * scale)
                    .write(to: folder.appending(path: "icon_\(points)x\(points)\(suffix).png"))
            }
        }
    }

    private static func png(pixels: Int) throws -> Data {
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
            let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw CocoaError(.fileWriteUnknown) }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
        draw()
        NSGraphicsContext.restoreGraphicsState()
        guard let data = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        return data
    }

    /// Draws in a 1024 point square.
    private static func draw() {
        func gray(_ white: CGFloat) -> NSColor { NSColor(white: white, alpha: 1) }
        func circle(_ radius: CGFloat, x: CGFloat = 512, y: CGFloat = 512) -> NSBezierPath {
            NSBezierPath(ovalIn: NSRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
        }
        let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
        NSGradient(starting: gray(0.26), ending: gray(0.09))?.draw(in: tile, angle: -90)
        NSGradient(starting: gray(0.92), ending: gray(0.62))?.draw(in: circle(300), angle: -90)
        gray(0.05).setFill()
        circle(258).fill()
        NSGradient(starting: NSColor(srgbRed: 0.10, green: 0.55, blue: 0.95, alpha: 1),
                   ending: NSColor(srgbRed: 0.05, green: 0.12, blue: 0.38, alpha: 1))?.draw(in: circle(190), angle: -60)
        gray(0.03).setFill()
        circle(88).fill()
        NSColor(white: 1, alpha: 0.85).setFill()
        circle(38, x: 440, y: 590).fill()
        NSColor(srgbRed: 1, green: 0.27, blue: 0.23, alpha: 1).setFill()
        circle(30, x: 812, y: 812).fill()
    }
}
