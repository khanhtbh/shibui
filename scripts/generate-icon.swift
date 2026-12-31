import AppKit

// Original artwork following the workflow: a frosted lavender shell with a rail of workspace
// marks (one active), an editor card behind, and a terminal card in front with a prompt and caret.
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

    func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a) }
    func rounded(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> NSBezierPath {
        NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r)
    }
    func shadowed(_ blur: CGFloat, _ dy: CGFloat, _ alpha: CGFloat, _ draw: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = blur; shadow.shadowOffset = NSSize(width: 0, height: -dy)
        shadow.shadowColor = rgb(0.16, 0.14, 0.40, alpha); shadow.set()
        draw()
        NSGraphicsContext.restoreGraphicsState()
    }

    // Shell: the frosted, theme-tinted window backdrop.
    let tile = rounded(100, 100, 824, 824, 185)
    shadowed(28, 12, 0.30) { rgb(0.9, 0.9, 1).setFill(); tile.fill() }
    NSGradient(starting: rgb(0.97, 0.97, 1.0), ending: rgb(0.76, 0.78, 0.96))!.draw(in: tile, angle: -70)
    rgb(1, 1, 1, 0.7).setStroke(); tile.lineWidth = 4; tile.stroke()

    // Workspace rail: three marks, the active one solid accent.
    for (i, active) in [true, false, false].enumerated() {
        let mark = rounded(160, 724 - CGFloat(i) * 112, 84, 84, 26)
        if active { shadowed(10, 4, 0.25) { rgb(0.36, 0.34, 0.80).setFill(); mark.fill() } }
        else { rgb(0.36, 0.34, 0.80, 0.20).setFill(); mark.fill() }
    }

    // Editor card behind: light, with code lines.
    let editor = rounded(300, 380, 560, 470, 64)
    shadowed(18, 8, 0.18) { rgb(1, 1, 1, 0.94).setFill(); editor.fill() }
    for (i, width) in [300, 220, 360, 180].enumerated() {
        let line = rounded(360 + (i == 1 || i == 2 ? 50 : 0), 770 - CGFloat(i) * 52, CGFloat(width), 22, 11)
        rgb(0.36, 0.34, 0.80, i == 0 ? 0.55 : 0.22).setFill(); line.fill()
    }

    // Terminal card in front: dark, with a prompt chevron and a block caret.
    let terminal = rounded(260, 170, 560, 400, 64)
    shadowed(30, 14, 0.40) { rgb(0.13, 0.12, 0.24).setFill(); terminal.fill() }
    rgb(1, 1, 1, 0.10).setStroke(); terminal.lineWidth = 3; terminal.stroke()
    let prompt = NSBezierPath()
    prompt.lineWidth = 46; prompt.lineCapStyle = .round; prompt.lineJoinStyle = .round
    prompt.move(to: NSPoint(x: 350, y: 450)); prompt.line(to: NSPoint(x: 440, y: 370)); prompt.line(to: NSPoint(x: 350, y: 290))
    rgb(0.62, 0.66, 1.0).setStroke(); prompt.stroke()
    rgb(0.93, 0.93, 1.0).setFill(); rounded(500, 270, 150, 46, 14).fill()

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
