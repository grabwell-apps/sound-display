// Draws the app icon (our own design: a dial with sound waves and a small screen) into an .iconset folder.
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
func draw(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let r = NSRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8)
    let bg = NSBezierPath(roundedRect: r, xRadius: s * 0.18, yRadius: s * 0.18)
    NSGradient(colors: [NSColor(red: 0.16, green: 0.36, blue: 0.95, alpha: 1), NSColor(red: 0.58, green: 0.30, blue: 0.93, alpha: 1)])!
        .draw(in: bg, angle: -60)
    // A dial.
    let c = NSPoint(x: s * 0.42, y: s * 0.5)
    NSColor.white.withAlphaComponent(0.95).setFill()
    NSBezierPath(ovalIn: NSRect(x: c.x - s * 0.16, y: c.y - s * 0.16, width: s * 0.32, height: s * 0.32)).fill()
    NSColor(red: 0.2, green: 0.3, blue: 0.85, alpha: 1).setStroke()
    let tick = NSBezierPath(); tick.lineWidth = s * 0.03; tick.lineCapStyle = .round
    tick.move(to: c); tick.line(to: NSPoint(x: c.x + s * 0.09, y: c.y + s * 0.09)); tick.stroke()
    // Sound waves.
    NSColor.white.withAlphaComponent(0.9).setStroke()
    for (i, rad) in [0.24, 0.31].enumerated() {
        let a = NSBezierPath(); a.lineWidth = s * (0.035 - CGFloat(i) * 0.008); a.lineCapStyle = .round
        a.appendArc(withCenter: c, radius: s * rad, startAngle: -40, endAngle: 40); a.stroke()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256),
                   ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! draw(px).write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}
