import AppKit

let arguments = CommandLine.arguments
guard arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: make-install-picture.swift out.tiff\n".utf8))
    exit(2)
}

func color(_ hex: Int) -> NSColor {
    NSColor(
        srgbRed: CGFloat(hex >> 16 & 0xff) / 255,
        green: CGFloat(hex >> 8 & 0xff) / 255,
        blue: CGFloat(hex & 0xff) / 255,
        alpha: 1
    )
}

let size = NSSize(width: 660, height: 392)
let navy = color(0x18285c)
let coral = color(0xfb5747)

func write(_ text: String, font: NSFont, color: NSColor, top: CGFloat) {
    let line = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
    let bounds = line.size()
    line.draw(at: NSPoint(x: (size.width - bounds.width) / 2, y: size.height - top - bounds.height))
}

func draw() {
    let area = NSRect(origin: .zero, size: size)
    NSGradient(
        starting: NSColor(srgbRed: 0.98, green: 0.98, blue: 0.99, alpha: 1),
        ending: NSColor(srgbRed: 0.90, green: 0.92, blue: 0.96, alpha: 1)
    )?.draw(in: area, angle: -90)

    let ring = NSBezierPath()
    ring.appendArc(
        withCenter: NSPoint(x: 330, y: -190),
        radius: 330,
        startAngle: 0,
        endAngle: 180
    )
    ring.lineWidth = 76
    navy.withAlphaComponent(0.045).setStroke()
    ring.stroke()

    write(
        "Drag Recall to Applications, then open it from there.",
        font: .systemFont(ofSize: 21, weight: .semibold),
        color: navy,
        top: 54
    )

    let tip = NSPoint(x: 377, y: 176)
    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 283, y: 176))
    arrow.curve(
        to: tip,
        controlPoint1: NSPoint(x: 310, y: 200),
        controlPoint2: NSPoint(x: 350, y: 200)
    )
    let heading = atan2(tip.y - 200, tip.x - 350)
    for turn in [CGFloat.pi * 0.8, -CGFloat.pi * 0.8] {
        arrow.move(to: tip)
        arrow.line(
            to: NSPoint(x: tip.x + 19 * cos(heading + turn), y: tip.y + 19 * sin(heading + turn))
        )
    }
    arrow.lineWidth = 4
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    coral.setStroke()
    arrow.stroke()
}

let image = NSImage(size: size)
for scale in [1, 2] {
    guard
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width) * scale,
            pixelsHigh: Int(size.height) * scale,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )?.retagging(with: .sRGB)
    else { exit(1) }
    bitmap.size = size
    guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { exit(1) }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    draw()
    NSGraphicsContext.restoreGraphicsState()
    image.addRepresentation(bitmap)
}
guard let data = image.tiffRepresentation(using: .lzw, factor: 0) else { exit(1) }
try data.write(to: URL(fileURLWithPath: arguments[1]))
