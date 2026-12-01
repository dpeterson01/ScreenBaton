import AppKit

func iconError(_ message: String) -> NSError {
    NSError(domain: "ScreenBaton.Icon", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
}

guard CommandLine.arguments.count == 2 else {
    throw iconError("Usage: swift scripts/generate-icon.swift output.iconset")
}
let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func drawIcon() throws {
    let tile = NSBezierPath(
        roundedRect: NSRect(x: 88, y: 88, width: 848, height: 848),
        xRadius: 192, yRadius: 192
    )
    guard let background = NSGradient(
        starting: NSColor(calibratedRed: 0.06, green: 0.16, blue: 0.42, alpha: 1),
        ending: NSColor(calibratedRed: 0.16, green: 0.52, blue: 0.96, alpha: 1)
    ), let baton = NSGradient(colors: [
        NSColor(calibratedRed: 0.05, green: 0.56, blue: 0.50, alpha: 1),
        NSColor(calibratedRed: 0.56, green: 1, blue: 0.86, alpha: 1),
        NSColor(calibratedRed: 0.12, green: 0.84, blue: 0.74, alpha: 1),
    ]) else {
        throw iconError("Could not create the app icon gradients.")
    }

    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
    shadow.shadowBlurRadius = 32
    shadow.shadowOffset = NSSize(width: 0, height: -12)
    shadow.set()
    NSColor(calibratedRed: 0.06, green: 0.16, blue: 0.42, alpha: 1).setFill()
    tile.fill()
    NSGraphicsContext.restoreGraphicsState()
    background.draw(in: tile, angle: 90)
    NSColor.white.withAlphaComponent(0.16).setStroke()
    tile.lineWidth = 2
    tile.stroke()

    let screen = NSBezierPath(
        roundedRect: NSRect(x: 236, y: 360, width: 552, height: 368),
        xRadius: 32, yRadius: 32
    )
    NSColor.white.withAlphaComponent(0.05).setFill()
    screen.fill()
    NSColor.white.withAlphaComponent(0.96).setStroke()
    screen.lineWidth = 38
    screen.stroke()
    let stand = NSBezierPath()
    stand.move(to: NSPoint(x: 512, y: 358))
    stand.line(to: NSPoint(x: 512, y: 262))
    stand.move(to: NSPoint(x: 410, y: 262))
    stand.line(to: NSPoint(x: 614, y: 262))
    stand.lineWidth = 38
    stand.lineCapStyle = .round
    stand.stroke()

    NSGraphicsContext.saveGraphicsState()
    let transform = NSAffineTransform()
    transform.translateX(by: 512, yBy: 544)
    transform.rotate(byDegrees: 38)
    transform.concat()
    let shaft = NSBezierPath(rect: NSRect(x: -176, y: -30, width: 352, height: 60))
    baton.draw(in: shaft, angle: 90)
    NSColor(calibratedRed: 0.05, green: 0.48, blue: 0.43, alpha: 1).setFill()
    NSRect(x: -176, y: -30, width: 8, height: 60).fill()
    NSColor(calibratedRed: 0.12, green: 0.68, blue: 0.60, alpha: 1).setFill()
    NSRect(x: 168, y: -30, width: 8, height: 60).fill()
    NSColor.white.withAlphaComponent(0.35).setFill()
    NSRect(x: -168, y: 17, width: 336, height: 3).fill()
    NSGraphicsContext.restoreGraphicsState()
}

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            throw iconError("Could not create the \(pixels)-pixel icon canvas.")
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        defer { NSGraphicsContext.restoreGraphicsState() }
        let factor = CGFloat(pixels) / 1024
        context.cgContext.scaleBy(x: factor, y: factor)
        try drawIcon()
        bitmap.size = NSSize(width: size, height: size)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw iconError("Could not encode the \(pixels)-pixel icon.")
        }
        let suffix = scale == 2 ? "@2x" : ""
        try png.write(to: output.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"), options: .atomic)
    }
}
