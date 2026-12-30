import AppKit

let source = URL(fileURLWithPath: CommandLine.arguments[1])
let output = URL(fileURLWithPath: CommandLine.arguments[2])
guard let face = NSImage(contentsOf: source), face.isValid else { fatalError("Missing icon foreground") }

func icon(_ pixels: Int) throws -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32)!
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    let scale = CGFloat(pixels) / 1024
    context.cgContext.scaleBy(x: scale, y: scale)
    let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
    let path = NSBezierPath(roundedRect: tile, xRadius: 186, yRadius: 186)
    context.cgContext.saveGState()
    context.cgContext.setShadow(offset: CGSize(width: 0, height: -10 * scale),
                                blur: 18 * scale, color: NSColor.black.withAlphaComponent(0.22).cgColor)
    NSColor.white.setFill()
    path.fill()
    context.cgContext.restoreGState()
    let cream = NSColor(srgbRed: 1, green: 0.977, blue: 0.91, alpha: 1)
    let apricot = NSColor(srgbRed: 1, green: 0.82, blue: 0.61, alpha: 1)
    NSGradient(starting: apricot, ending: cream)?.draw(in: path, angle: 90)
    NSColor.white.withAlphaComponent(0.75).setStroke()
    path.lineWidth = 5
    path.stroke()
    let edge: CGFloat = pixels <= 32 ? 800 : 760
    context.imageInterpolation = .high
    face.draw(in: NSRect(x: (1024 - edge) / 2, y: (1024 - edge) / 2, width: edge, height: edge))
    NSGraphicsContext.restoreGraphicsState()
    guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    return png
}

for size in [16, 32, 128, 256, 512] {
    for factor in 1...2 {
        let suffix = factor == 1 ? "" : "@2x"
        let file = output.appendingPathComponent("icon_\(size)x\(size)\(suffix).png")
        try icon(size * factor).write(to: file)
    }
}
