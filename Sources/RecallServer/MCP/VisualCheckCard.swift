import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum VisualCheckCard {
    static let length = 6
    static let mimeType = "image/png"
    static let width = 520
    static let height = 220
    static let fontName = "Menlo-Bold"
    static let fontSize = 112.0
    static let gap = 10.0

    static func code() -> String {
        var generator = SystemRandomNumberGenerator()
        return String(
            (0..<length).map { _ in
                Character(String(Int.random(in: 0...9, using: &generator)))
            }
        )
    }

    static func png(_ code: String) -> Data? {
        guard code.count == length, code.allSatisfy({ ("0"..."9").contains($0) }),
            let font = font(),
            let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            )
        else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        let lines = code.map { digit in
            CTLineCreateWithAttributedString(
                NSAttributedString(
                    string: String(digit),
                    attributes: [
                        NSAttributedString.Key(kCTFontAttributeName as String): font,
                        NSAttributedString.Key(
                            kCTForegroundColorFromContextAttributeName as String
                        ): true,
                    ]
                )
            )
        }
        let advance = lines.map { CTLineGetTypographicBounds($0, nil, nil, nil) }.max() ?? 0
        let total = Double(length) * advance + Double(length - 1) * gap
        let baseline = (Double(height) - CTFontGetCapHeight(font)) / 2
        var x = (Double(width) - total) / 2
        for line in lines {
            let used = CTLineGetTypographicBounds(line, nil, nil, nil)
            context.textPosition = CGPoint(x: x + (advance - used) / 2, y: baseline)
            CTLineDraw(line, context)
            x += advance + gap
        }
        guard let image = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard
            let destination = CGImageDestinationCreateWithData(
                data as CFMutableData,
                UTType.png.identifier as CFString,
                1,
                nil
            )
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    static func font() -> CTFont? {
        let font = CTFontCreateWithName(fontName as CFString, fontSize, nil)
        guard CTFontCopyPostScriptName(font) as String == fontName else { return nil }
        return font
    }
}
