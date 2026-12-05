import CoreGraphics
import CoreText
import CoreVideo
import Foundation

public enum TextPicture {
    public static func draw(
        _ lines: [String],
        fontSize: CGFloat,
        origin: CGPoint = CGPoint(x: 24, y: 24),
        in context: CGContext,
        height: Int
    ) {
        let font = CTFontCreateWithName("Helvetica" as CFString, fontSize, nil)
        for (row, text) in lines.enumerated() {
            let attributed = NSAttributedString(
                string: text,
                attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String):
                        CGColor(gray: 0, alpha: 1),
                ]
            )
            let line = CTLineCreateWithAttributedString(attributed)
            let y = CGFloat(height) - origin.y - fontSize * 1.5 * CGFloat(row + 1)
            context.textPosition = CGPoint(x: origin.x, y: y)
            CTLineDraw(line, context)
        }
    }

    public static func image(
        _ lines: [String],
        width: Int,
        height: Int,
        fontSize: CGFloat
    ) -> CGImage? {
        guard
            let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            )
        else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        draw(lines, fontSize: fontSize, in: context, height: height)
        return context.makeImage()
    }

    public static func pixelBuffer(
        _ lines: [String],
        width: Int,
        height: Int,
        fontSize: CGFloat,
        origin: CGPoint = CGPoint(x: 24, y: 24)
    ) -> CVPixelBuffer? {
        PixelBuffers.make(width: width, height: height) { context in
            draw(lines, fontSize: fontSize, origin: origin, in: context, height: height)
        }
    }
}
