// Draws the app icon: a container filled from the bottom, with the room left above it.
// Usage: swift make-icon.swift <AppIcon.iconset folder>
import AppKit

let folder = CommandLine.arguments[1]
try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)

func color(_ hex: Int) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

func draw(pixels: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                  bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let unit = CGFloat(pixels) / 1024
    func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> NSRect {
        NSRect(x: x * unit, y: y * unit, width: width * unit, height: height * unit)
    }

    let background = NSBezierPath(roundedRect: box(100, 100, 824, 824), xRadius: 186 * unit, yRadius: 186 * unit)
    NSGradient(starting: color(0x34425E), ending: color(0x141B2B))!.draw(in: background, angle: -90)

    let tank = NSBezierPath(roundedRect: box(318, 232, 388, 560), xRadius: 76 * unit, yRadius: 76 * unit)
    NSGraphicsContext.saveGraphicsState()
    tank.addClip()
    color(0xFFFFFF).withAlphaComponent(0.08).setFill()
    box(318, 232, 388, 560).fill()
    // The same colours as the app's chart, stacked from the bottom.
    var base: CGFloat = 232
    for (hex, height) in [(0x3987E5, 112), (0xD95926, 52), (0x199E70, 70), (0xC98500, 36), (0xD55181, 42)] {
        color(hex).setFill()
        box(318, base, 388, CGFloat(height)).fill()
        base += CGFloat(height) + 8
    }
    NSGraphicsContext.restoreGraphicsState()
    color(0xF0EFEC).setStroke()
    tank.lineWidth = max(1, 26 * unit)
    tank.stroke()

    // An arrow into the empty part.
    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 444 * unit, y: 668 * unit))
    arrow.line(to: NSPoint(x: 512 * unit, y: 732 * unit))
    arrow.line(to: NSPoint(x: 580 * unit, y: 668 * unit))
    arrow.move(to: NSPoint(x: 512 * unit, y: 726 * unit))
    arrow.line(to: NSPoint(x: 512 * unit, y: 610 * unit))
    arrow.lineWidth = max(1, 30 * unit)
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    arrow.stroke()

    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try draw(pixels: size).write(to: URL(fileURLWithPath: "\(folder)/icon_\(size)x\(size).png"))
    try draw(pixels: size * 2).write(to: URL(fileURLWithPath: "\(folder)/icon_\(size)x\(size)@2x.png"))
}
