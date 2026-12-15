// Draws the Slate app icon (a clapperboard whose rows read like a folder list) and writes an .iconset.
// Usage: swift Tools/make-icon.swift Resources/Slate.iconset && iconutil -c icns Resources/Slate.iconset
import AppKit

func color(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a)
}
let cream = color(0xF4F1EA), ink = color(0x1B1D24), amber = color(0xF5A623)

func stripeBar(width: CGFloat, height: CGFloat, phase: CGFloat) {
    let clip = NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: width, height: height), xRadius: 14, yRadius: 14)
    cream.setFill(); clip.fill()
    NSGraphicsContext.saveGraphicsState(); clip.addClip()
    ink.setFill()
    var x: CGFloat = -height + phase
    while x < width {
        let p = NSBezierPath()
        p.move(to: NSPoint(x: x, y: 0)); p.line(to: NSPoint(x: x + 44, y: 0))
        p.line(to: NSPoint(x: x + 44 + 46, y: height)); p.line(to: NSPoint(x: x + 46, y: height)); p.close()
        p.fill(); x += 88
    }
    NSGraphicsContext.restoreGraphicsState()
}

func render(_ px: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let t = NSAffineTransform(); t.scaleX(by: CGFloat(px) / 1024, yBy: CGFloat(px) / 1024); t.concat()

    // body: macOS icon grid (824 squircle on a 1024 canvas) with a soft shadow
    let body = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGraphicsContext.saveGraphicsState()
    let sh = NSShadow(); sh.shadowBlurRadius = 26; sh.shadowOffset = NSSize(width: 0, height: -12); sh.shadowColor = color(0, 0.40); sh.set()
    color(0x14161C).setFill(); body.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: color(0x434958), ending: color(0x14161C))!.draw(in: body, angle: -90)

    // centre the whole mark in the squircle
    let shift = NSAffineTransform(); shift.translateX(by: 0, yBy: -48); shift.concat()

    // slate board
    let boardX: CGFloat = 252, boardW: CGFloat = 520
    let board = NSBezierPath(roundedRect: NSRect(x: boardX, y: 296, width: boardW, height: 312), xRadius: 26, yRadius: 26)
    cream.setFill(); board.fill()

    // three rows = Media / Saves / Exports
    let rows: [(CGFloat, CGFloat)] = [(500, 300), (424, 214), (348, 258)]
    for (y, w) in rows {
        let dot = NSBezierPath(roundedRect: NSRect(x: boardX + 48, y: y, width: 40, height: 40), xRadius: 11, yRadius: 11)
        amber.setFill(); dot.fill()
        let bar = NSBezierPath(roundedRect: NSRect(x: boardX + 112, y: y + 5, width: w, height: 30), xRadius: 15, yRadius: 15)
        ink.withAlphaComponent(0.88).setFill(); bar.fill()
    }

    // fixed striped strip on top of the board
    NSGraphicsContext.saveGraphicsState()
    let t1 = NSAffineTransform(); t1.translateX(by: boardX, yBy: 612); t1.concat()
    stripeBar(width: boardW, height: 74, phase: 0)
    NSGraphicsContext.restoreGraphicsState()

    // the clapper stick, hinged on the left and swung open
    NSGraphicsContext.saveGraphicsState()
    let t2 = NSAffineTransform(); t2.translateX(by: boardX, yBy: 700); t2.rotate(byDegrees: 13); t2.concat()
    stripeBar(width: boardW, height: 74, phase: 44)
    NSGraphicsContext.restoreGraphicsState()

    // hinge pin
    let pin = NSBezierPath(ovalIn: NSRect(x: boardX + 14, y: 700 + 6, width: 40, height: 40))
    amber.setFill(); pin.fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Slate.iconset"
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256),
                   ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    let data = render(px).representation(using: .png, properties: [:])!
    try! data.write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}
print("wrote \(out)")
