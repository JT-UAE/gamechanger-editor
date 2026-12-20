// Draws the app icon (a small wiring grid) and writes AppIcon.iconset PNGs.
import AppKit
let out = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px) / 1024
    let bg = NSBezierPath(roundedRect: NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s), xRadius: 185 * s, yRadius: 185 * s)
    NSColor(red: 0.07, green: 0.08, blue: 0.10, alpha: 1).setFill(); bg.fill()
    let cols = 6, x0: CGFloat = 250, dx: CGFloat = 105
    NSColor(white: 0.30, alpha: 1).setStroke()
    for c in 0..<cols {
        let p = NSBezierPath(); p.lineWidth = 14 * s
        p.move(to: NSPoint(x: (x0 + CGFloat(c) * dx) * s, y: 230 * s)); p.line(to: NSPoint(x: (x0 + CGFloat(c) * dx) * s, y: 800 * s)); p.stroke()
    }
    let green = NSColor(red: 0.36, green: 0.79, blue: 0.23, alpha: 1)
    let amber = NSColor(red: 0.88, green: 0.63, blue: 0.13, alpha: 1)
    let bars: [(Int, Int, CGFloat, NSColor)] = [(3, 5, 700, green), (0, 3, 590, green), (1, 5, 400, amber), (0, 1, 290, green)]
    for (a, b, y, col) in bars {
        col.setStroke()
        let p = NSBezierPath(); p.lineWidth = 46 * s; p.lineCapStyle = .round
        p.move(to: NSPoint(x: (x0 + CGFloat(a) * dx) * s, y: y * s)); p.line(to: NSPoint(x: (x0 + CGFloat(b) * dx) * s, y: y * s)); p.stroke()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256),
                   ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! draw(px).write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}
