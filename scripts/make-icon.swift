// Draws the app icon, a pointer diving into water, and writes it as an .icns file.
// Usage: swift scripts/make-icon.swift <output.icns>
import AppKit

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: r, green: g, blue: b, alpha: a)
}
let coral = color(0.91, 0.42, 0.32)

/// Everything is laid out on a 1024 point canvas, origin bottom left.
func draw() {
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    tile.addClip()
    NSGradient(starting: color(0.13, 0.47, 0.56), ending: color(0.45, 0.80, 0.82))!.draw(in: tile.bounds, angle: 90)

    func water(level: CGFloat, height: CGFloat, shift: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        let length: CGFloat = 412
        var x = 100 - shift
        path.move(to: NSPoint(x: x, y: level))
        var up = true
        while x < 924 {
            let crest = level + (up ? height : -height), half = length / 2
            path.curve(to: NSPoint(x: x + half, y: level),
                       controlPoint1: NSPoint(x: x + half * 0.36, y: crest),
                       controlPoint2: NSPoint(x: x + half * 0.64, y: crest))
            x += half
            up.toggle()
        }
        path.line(to: NSPoint(x: x, y: 0))
        path.line(to: NSPoint(x: 100 - shift, y: 0))
        path.close()
        return path
    }
    let sea = water(level: 388, height: 52, shift: 60)
    NSGradient(starting: color(0.03, 0.17, 0.27), ending: color(0.07, 0.34, 0.45))!.draw(in: sea, angle: 90)

    // The ripple where the pointer goes in: the coral ring the app draws where it acts.
    let entry = NSPoint(x: 598, y: 366)
    for (width, line, alpha) in [(CGFloat(250), CGFloat(26), CGFloat(1)), (420, 16, 0.5)] {
        let ring = NSBezierPath(ovalIn: NSRect(x: entry.x - width / 2, y: entry.y - width * 0.17,
                                               width: width, height: width * 0.34))
        ring.lineWidth = line
        coral.withAlphaComponent(alpha).setStroke()
        ring.stroke()
    }

    // An upright pointer, tip at the origin, turned so that it noses down and to the right.
    let outline: [(CGFloat, CGFloat)] = [(0, 0), (0, -14), (3.3, -10.9), (5.5, -16), (8.3, -14.8),
                                         (6.1, -9.9), (10.4, -9.9)]
    let pointer = NSBezierPath()
    pointer.move(to: .zero)
    for (x, y) in outline.dropFirst() { pointer.line(to: NSPoint(x: x, y: y)) }
    pointer.close()
    pointer.transform(using: AffineTransform(rotationByDegrees: 184))
    pointer.transform(using: AffineTransform(scale: 29))
    pointer.transform(using: AffineTransform(translationByX: entry.x, byY: entry.y))
    pointer.lineJoinStyle = .round
    pointer.lineWidth = 30

    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = color(0, 0.08, 0.14, 0.4)
    shadow.shadowBlurRadius = 36
    shadow.shadowOffset = NSSize(width: 0, height: -18)
    shadow.set()
    NSColor.white.setStroke()
    NSColor.white.setFill()
    let context = NSGraphicsContext.current!.cgContext
    context.beginTransparencyLayer(auxiliaryInfo: nil)
    pointer.fill()
    pointer.stroke()
    context.endTransparencyLayer()
    NSGraphicsContext.restoreGraphicsState()
}

func png(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let shrink = NSAffineTransform()
    shrink.scale(by: CGFloat(pixels) / 1024)
    shrink.concat()
    draw()
    NSGraphicsContext.current = nil
    return rep.representation(using: .png, properties: [:])!
}

let output = URL(fileURLWithPath: CommandLine.arguments[1])
let set = FileManager.default.temporaryDirectory.appendingPathComponent("Claudedive-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: set) }
for size in [16, 32, 128, 256, 512] {
    try png(pixels: size).write(to: set.appendingPathComponent("icon_\(size)x\(size).png"))
    try png(pixels: size * 2).write(to: set.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["--convert", "icns", "--output", output.path, set.path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { exit(1) }
