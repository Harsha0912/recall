import AppKit

let arguments = CommandLine.arguments
guard arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: make-app-icon.swift out.iconset\n".utf8))
    exit(2)
}
let folder = URL(fileURLWithPath: arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

let dayAroundTheRing: [(turn: CGFloat, color: Int, alpha: CGFloat)] = [
    (0.0000, 0x6da8e5, 1.00),
    (0.0507, 0x71abe6, 1.00),
    (0.1347, 0x82b7ea, 1.00),
    (0.2042, 0xaacdee, 1.00),
    (0.2486, 0xd6e1eb, 1.00),
    (0.2556, 0xdde3e7, 1.00),
    (0.2819, 0xfbdaaf, 1.00),
    (0.3000, 0xffc380, 1.00),
    (0.3146, 0xff9c5d, 1.00),
    (0.3264, 0xfe7451, 1.00),
    (0.3347, 0xe45e62, 1.00),
    (0.3389, 0xca576f, 1.00),
    (0.3438, 0xab4e7a, 0.95),
    (0.3486, 0x8f487f, 0.86),
    (0.3583, 0x5a3d80, 0.58),
    (0.3688, 0x3f3371, 0.27),
    (0.3736, 0x332e6a, 0.16),
    (0.3806, 0x292961, 0.04),
    (0.3861, 0x25265a, 0.00),
    (0.6139, 0x1c2c5f, 0.00),
    (0.6194, 0x1f2f67, 0.04),
    (0.6264, 0x263672, 0.16),
    (0.6312, 0x2e3c7b, 0.27),
    (0.6424, 0x454b91, 0.60),
    (0.6514, 0x6d5c9e, 0.86),
    (0.6563, 0x8966a0, 0.95),
    (0.6597, 0xa26c9b, 0.99),
    (0.6646, 0xc77393, 1.00),
    (0.6736, 0xf38e7d, 1.00),
    (0.6847, 0xffb795, 1.00),
    (0.7007, 0xfedabf, 1.00),
    (0.7208, 0xefe4e1, 1.00),
    (0.7458, 0xcfe1f2, 1.00),
    (0.7972, 0xa5cdf0, 1.00),
    (0.8653, 0x82b7ea, 1.00),
    (0.9493, 0x71abe6, 1.00),
    (1.0000, 0x6da8e5, 1.00),
]

func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat(hex >> 16 & 0xff) / 255,
        green: CGFloat(hex >> 8 & 0xff) / 255,
        blue: CGFloat(hex & 0xff) / 255,
        alpha: alpha
    )
}

func gradient(_ stops: [(CGFloat, CGColor)]) -> CGGradient {
    guard
        let gradient = CGGradient(
            colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
            colors: stops.map(\.1) as CFArray,
            locations: stops.map(\.0)
        )
    else {
        FileHandle.standardError.write(Data("could not make a gradient\n".utf8))
        exit(1)
    }
    return gradient
}

func circle(_ radius: CGFloat) -> CGRect {
    CGRect(x: 512 - radius, y: 512 - radius, width: radius * 2, height: radius * 2)
}

func drawLogo(in context: CGContext, small: Bool) {
    let plate = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: plate, cornerWidth: 186, cornerHeight: 186, transform: nil)
    let top = CGPoint(x: 512, y: 100)
    let bottom = CGPoint(x: 512, y: 924)
    let center = CGPoint(x: 512, y: 512)

    context.saveGState()
    context.addPath(shape)
    context.clip()
    context.drawLinearGradient(
        gradient([(0, color(0x2a3f82)), (0.55, color(0x18285c)), (1, color(0x101c44))]),
        start: top,
        end: bottom,
        options: []
    )

    let radius: CGFloat = small ? 262 : 258
    let width: CGFloat = small ? 134 : 116
    context.saveGState()
    context.addEllipse(in: circle(radius + width / 2))
    context.addEllipse(in: circle(radius - width / 2))
    context.clip(using: .evenOdd)
    CGContextDrawConicGradient(
        context,
        gradient(dayAroundTheRing.map { ($0.turn, color($0.color, $0.alpha)) }),
        center,
        -.pi / 2
    )
    context.restoreGState()

    context.drawRadialGradient(
        gradient([(0, color(0xff6b57, 0.4)), (1, color(0xff6b57, 0))]),
        startCenter: center,
        startRadius: 60,
        endCenter: center,
        endRadius: 190,
        options: .drawsBeforeStartLocation
    )
    context.addEllipse(in: circle(small ? 112 : 98))
    context.clip()
    context.drawLinearGradient(
        gradient([(0, color(0xff8268)), (1, color(0xfb5747))]),
        start: CGPoint(x: 512, y: 412),
        end: CGPoint(x: 512, y: 612),
        options: []
    )
    context.restoreGState()

    guard !small else { return }
    context.addPath(
        CGPath(
            roundedRect: plate.insetBy(dx: 1.5, dy: 1.5),
            cornerWidth: 186,
            cornerHeight: 186,
            transform: nil
        )
    )
    context.setLineWidth(4)
    context.replacePathWithStrokedPath()
    context.clip()
    context.drawLinearGradient(
        gradient([
            (0, color(0xffffff, 0.4)), (0.45, color(0xffffff, 0.18)), (1, color(0xffffff, 0.24)),
        ]),
        start: top,
        end: bottom,
        options: []
    )
}

func picture(pixels: Int) -> Data? {
    guard
        let space = CGColorSpace(name: CGColorSpace.sRGB),
        let context = CGContext(
            data: nil,
            width: pixels,
            height: pixels,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    else { return nil }
    let unit = CGFloat(pixels) / 1_024
    context.translateBy(x: 0, y: CGFloat(pixels))
    context.scaleBy(x: unit, y: -unit)
    drawLogo(in: context, small: pixels <= 48)
    return context.makeImage().flatMap {
        NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:])
    }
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
