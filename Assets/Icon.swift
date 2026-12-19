import AppKit

// Render a transparent 1024px master, with the standard macOS icon inset.
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)

func rgb(_ hex: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: 1)
}

let frame = NSRect(x: 100, y: 100, width: 824, height: 824)
let tile = NSBezierPath(roundedRect: frame, xRadius: 186, yRadius: 186)
NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowBlurRadius = 24
shadow.shadowOffset = NSSize(width: 0, height: -14)
shadow.shadowColor = NSColor.black.withAlphaComponent(0.32)
shadow.set()
rgb(0x151840).setFill()
tile.fill()
NSGraphicsContext.restoreGraphicsState()
NSGradient(colors: [rgb(0x7774ff), rgb(0x4543ce), rgb(0x1b205c)])!.draw(in: tile, angle: -62)
NSColor.white.withAlphaComponent(0.22).setStroke()
tile.lineWidth = 4
tile.stroke()

let center = NSPoint(x: 512, y: 502)
func arc(_ start: CGFloat, _ end: CGFloat, color: NSColor) {
    let path = NSBezierPath()
    path.appendArc(withCenter: center, radius: 279, startAngle: start, endAngle: end, clockwise: true)
    path.lineWidth = 64
    path.lineCapStyle = .round
    color.setStroke()
    path.stroke()
}
arc(218, -38, color: NSColor.white.withAlphaComponent(0.19))
arc(218, 42, color: rgb(0x7ef2e0))
let angle = 42.0 * Double.pi / 180
let end = NSPoint(x: center.x + 279 * cos(angle), y: center.y + 279 * sin(angle))
NSColor.white.setFill()
NSBezierPath(ovalIn: NSRect(x: end.x - 44, y: end.y - 44, width: 88, height: 88)).fill()
for (index, height) in [140, 240, 340].enumerated() {
    let rect = NSRect(x: 364 + 110 * index, y: 264, width: 76, height: height)
    let bar = NSBezierPath(roundedRect: rect, xRadius: 38, yRadius: 38)
    NSGradient(starting: rgb(0xd5d6ff), ending: .white)!.draw(in: bar, angle: 90)
}
try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
