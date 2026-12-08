import AppKit

// Original artwork: a light browser-style editor card with a code caret on a
// translucent lavender shell, echoing Shibui's tab-and-card workspace.
let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func render(_ pixels: Int) throws -> Data {
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
        throw NSError(domain: "Shibui.Icon", code: 1)
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    let transform = NSAffineTransform()
    transform.scale(by: CGFloat(pixels) / 1024)
    transform.concat()

    let tile = NSBezierPath(roundedRect: NSRect(x: 56, y: 56, width: 912, height: 912), xRadius: 220, yRadius: 220)
    NSGradient(starting: NSColor(srgbRed: 0.99, green: 0.995, blue: 1.0, alpha: 1), ending: NSColor(srgbRed: 0.78, green: 0.82, blue: 0.98, alpha: 1))!.draw(in: tile, angle: 48)
    NSColor(srgbRed: 0.43, green: 0.45, blue: 0.78, alpha: 0.45).setStroke()
    tile.lineWidth = 5
    tile.stroke()

    // Raised editor card and browser tab echo the workspace's main surfaces.
    let card = NSBezierPath(roundedRect: NSRect(x: 150, y: 190, width: 724, height: 640), xRadius: 96, yRadius: 96)
    NSColor.white.withAlphaComponent(0.92).setFill(); card.fill()
    NSColor(srgbRed: 0.45, green: 0.47, blue: 0.78, alpha: 0.28).setStroke()
    card.lineWidth = 4; card.stroke()
    let tab = NSBezierPath(roundedRect: NSRect(x: 270, y: 760, width: 350, height: 116), xRadius: 42, yRadius: 42)
    NSColor.white.withAlphaComponent(0.96).setFill(); tab.fill()
    let tabDot = NSBezierPath(ovalIn: NSRect(x: 310, y: 798, width: 28, height: 28))
    NSColor(srgbRed: 0.43, green: 0.38, blue: 0.82, alpha: 1).setFill(); tabDot.fill()

    let marks = NSBezierPath()
    marks.lineWidth = 58
    marks.lineCapStyle = .round
    marks.lineJoinStyle = .round
    marks.move(to: NSPoint(x: 350, y: 610)); marks.line(to: NSPoint(x: 270, y: 510)); marks.line(to: NSPoint(x: 350, y: 410))
    marks.move(to: NSPoint(x: 674, y: 610)); marks.line(to: NSPoint(x: 754, y: 510)); marks.line(to: NSPoint(x: 674, y: 410))
    NSColor(srgbRed: 0.22, green: 0.20, blue: 0.58, alpha: 1).setStroke(); marks.stroke()
    let caret = NSBezierPath()
    caret.lineWidth = 54; caret.lineCapStyle = .round
    caret.move(to: NSPoint(x: 570, y: 690)); caret.line(to: NSPoint(x: 454, y: 330))
    NSColor(srgbRed: 0.29, green: 0.46, blue: 0.88, alpha: 1).setStroke(); caret.stroke()

    context.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()
    guard let png = bitmap.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "Shibui.Icon", code: 1)
    }
    return png
}

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)" + (scale == 2 ? "@2x" : "") + ".png"
        try render(points * scale).write(to: output.appendingPathComponent(name))
    }
}
