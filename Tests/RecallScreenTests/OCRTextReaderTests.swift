import CoreGraphics
import CoreText
import Foundation
import Testing

@testable import RecallScreen

/// Draws black lines of text on a white image, first line at the top.
private func image(lines: [String]) throws -> CGImage {
    let width = 800
    let height = 100 + lines.count * 80
    let context = try #require(
        CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )
    )
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))

    let attributes: [NSAttributedString.Key: Any] = [
        NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName(
            "Helvetica" as CFString,
            48,
            nil
        ),
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(
            gray: 0,
            alpha: 1
        ),
    ]
    for (index, line) in lines.enumerated() {
        let ctLine = CTLineCreateWithAttributedString(
            NSAttributedString(string: line, attributes: attributes)
        )
        // CoreGraphics puts y = 0 at the bottom, so the first line goes highest.
        context.textPosition = CGPoint(x: 40, y: height - 90 - index * 80)
        CTLineDraw(ctLine, context)
    }
    return try #require(context.makeImage())
}

@Test func readsLinesTopToBottom() throws {
    let text = try OCRTextReader.text(in: image(lines: ["Hello world", "Good morning"]))
    #expect(text == "Hello world\nGood morning")
}

@Test func blankImageGivesEmptyText() throws {
    #expect(try OCRTextReader.text(in: image(lines: [])) == "")
}
