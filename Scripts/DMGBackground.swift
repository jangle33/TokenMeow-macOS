import AppKit

// Finder uses points. Supply a matching bitmap at both display densities.
let output = URL(fileURLWithPath: CommandLine.arguments[1])
let size = NSSize(width: 620, height: 340)
let image = NSImage(size: size)
for scale in [1, 2] {
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil,
                                       pixelsWide: Int(size.width) * scale,
                                       pixelsHigh: Int(size.height) * scale,
                                       bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                       isPlanar: false, colorSpaceName: .deviceRGB,
                                       bytesPerRow: 0, bitsPerPixel: 0) else {
        throw CocoaError(.fileWriteUnknown)
    }
    bitmap.size = size
    NSGraphicsContext.saveGraphicsState()
    guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw CocoaError(.fileWriteUnknown) }
    NSGraphicsContext.current = context
    let cream = NSColor(srgbRed: 1, green: 0.987, blue: 0.95, alpha: 1)
    let apricot = NSColor(srgbRed: 1, green: 0.91, blue: 0.80, alpha: 1)
    NSGradient(starting: apricot, ending: cream)?.draw(in: NSRect(origin: .zero, size: size), angle: 90)

    func label(_ text: String, y: CGFloat, font: NSFont, ink: NSColor) {
        let style: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
        let width = text.size(withAttributes: style).width
        text.draw(at: NSPoint(x: ((size.width - width) / 2).rounded(), y: y), withAttributes: style)
    }
    label("将 Token喵 拖到「应用程序」", y: 270, font: .systemFont(ofSize: 23, weight: .semibold),
          ink: NSColor(srgbRed: 0.34, green: 0.16, blue: 0.06, alpha: 1))
    label("安装后，从「应用程序」启动，在菜单栏找到猫咪。", y: 32, font: .systemFont(ofSize: 14),
          ink: NSColor(srgbRed: 0.46, green: 0.25, blue: 0.13, alpha: 1))

    let arrow = NSBezierPath()
    arrow.lineWidth = 6
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    arrow.move(to: NSPoint(x: 264, y: 180))
    arrow.line(to: NSPoint(x: 356, y: 180))
    arrow.move(to: NSPoint(x: 337, y: 199))
    arrow.line(to: NSPoint(x: 356, y: 180))
    arrow.line(to: NSPoint(x: 337, y: 161))
    NSColor(srgbRed: 0.92, green: 0.41, blue: 0.09, alpha: 1).setStroke()
    arrow.stroke()
    NSGraphicsContext.restoreGraphicsState()
    image.addRepresentation(bitmap)
}
guard let data = image.tiffRepresentation(using: .lzw, factor: 1) else {
    throw CocoaError(.fileWriteUnknown)
}
try data.write(to: output)
