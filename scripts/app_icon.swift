import AppKit

// 使用同一套矢量路径绘制各档 Dock 图标。坐标原点在左下，基准画布为 1024。
func render(_ pixels: Int) -> Data {
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                 isPlanar: false, colorSpaceName: .deviceRGB,
                                 bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: image)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    defer { NSGraphicsContext.restoreGraphicsState() }
    let scale = CGFloat(pixels) / 1024
    context.cgContext.scaleBy(x: scale, y: scale)

    let face = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824),
                            xRadius: 190, yRadius: 190)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = .black.withAlphaComponent(0.25)
    shadow.shadowOffset = NSSize(width: 0, height: -12 * scale)
    shadow.shadowBlurRadius = 24 * scale
    shadow.set()
    NSColor.systemBlue.setFill()
    face.fill()
    NSGraphicsContext.restoreGraphicsState()
    let sea = NSColor(srgbRed: 0.02, green: 0.78, blue: 0.76, alpha: 1)
    let blue = NSColor(srgbRed: 0.03, green: 0.21, blue: 0.65, alpha: 1)
    NSGradient(starting: sea, ending: blue)!.draw(in: face, angle: -65)
    face.addClip()
    NSColor.white.withAlphaComponent(0.24).setStroke()
    face.lineWidth = 10
    face.stroke()

    // 街区网格、V 形路线和终点标记。
    if pixels >= 64 {
        let grid = NSBezierPath()
        for n in stride(from: -760, through: 1200, by: 230) {
            grid.move(to: NSPoint(x: n, y: 0))
            grid.line(to: NSPoint(x: n + 450, y: 1024))
            grid.move(to: NSPoint(x: 0, y: n + 450))
            grid.line(to: NSPoint(x: 1024, y: n))
        }
        grid.lineWidth = 20
        NSColor.white.withAlphaComponent(0.09).setStroke()
        grid.stroke()
    }
    let route = NSBezierPath()
    route.move(to: NSPoint(x: 282, y: 660))
    route.line(to: NSPoint(x: 431, y: 339))
    route.curve(to: NSPoint(x: 554, y: 337), controlPoint1: NSPoint(x: 458, y: 281),
                controlPoint2: NSPoint(x: 526, y: 281))
    route.line(to: NSPoint(x: 696, y: 633))
    route.lineWidth = 86
    route.lineCapStyle = .round
    NSColor.white.setStroke()
    route.stroke()
    func dot(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ color: NSColor) {
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: x - radius, y: y - radius,
                                    width: 2 * radius, height: 2 * radius)).fill()
    }
    dot(282, 660, 87, .white)
    dot(282, 660, 48, blue)
    dot(696, 656, 137, .white)
    dot(696, 656, 92, NSColor(srgbRed: 0.03, green: 0.48, blue: 0.72, alpha: 1))
    dot(696, 656, 56, NSColor(srgbRed: 0.56, green: 1, blue: 0.68, alpha: 1))
    return image.representation(using: .png, properties: [:])!
}

let directory = URL(fileURLWithPath: CommandLine.arguments[1])
for size in [16, 32, 128, 256, 512] {
    for factor in [1, 2] {
        let suffix = factor == 2 ? "@2x" : ""
        let file = directory.appendingPathComponent("icon_\(size)x\(size)\(suffix).png")
        try render(size * factor).write(to: file)
    }
}
