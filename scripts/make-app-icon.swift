import AppKit

let arguments = CommandLine.arguments
guard arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: make-app-icon.swift out.iconset\n".utf8))
    exit(2)
}
let folder = URL(fileURLWithPath: arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func picture(pixels: Int) -> Data? {
    guard
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixels,
            pixelsHigh: pixels,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ),
        let context = NSGraphicsContext(bitmapImageRep: bitmap)
    else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    let side = CGFloat(pixels)
    let unit = side / 1_024
    let plate = NSRect(x: 100 * unit, y: 100 * unit, width: 824 * unit, height: 824 * unit)
    let shape = NSBezierPath(roundedRect: plate, xRadius: 185 * unit, yRadius: 185 * unit)
    NSGradient(
        starting: NSColor(calibratedRed: 0.16, green: 0.22, blue: 0.42, alpha: 1),
        ending: NSColor(calibratedRed: 0.07, green: 0.09, blue: 0.2, alpha: 1)
    )?.draw(in: shape, angle: -90)
    let center = NSPoint(x: side / 2, y: side / 2)
    let radius = 250 * unit
    NSColor.white.set()
    let loop = NSBezierPath()
    loop.appendArc(withCenter: center, radius: radius, startAngle: 130, endAngle: 50)
    loop.lineWidth = 58 * unit
    loop.lineCapStyle = .round
    loop.stroke()
    let angle = CGFloat.pi * 130 / 180
    let tip = NSPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
    let head = NSBezierPath()
    head.move(to: NSPoint(x: tip.x - 122 * unit, y: tip.y + 14 * unit))
    head.line(to: NSPoint(x: tip.x + 32 * unit, y: tip.y + 94 * unit))
    head.line(to: NSPoint(x: tip.x + 46 * unit, y: tip.y - 80 * unit))
    head.close()
    head.fill()
    NSColor(calibratedRed: 1, green: 0.36, blue: 0.33, alpha: 1).set()
    let dot = 100 * unit
    NSBezierPath(
        ovalIn: NSRect(x: center.x - dot, y: center.y - dot, width: dot * 2, height: dot * 2)
    ).fill()
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])
}

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let suffix = scale == 1 ? "" : "@2x"
        let name = "icon_\(points)x\(points)\(suffix).png"
        guard let data = picture(pixels: points * scale) else {
            FileHandle.standardError.write(Data("could not draw \(name)\n".utf8))
            exit(1)
        }
        try data.write(to: folder.appendingPathComponent(name))
    }
}
