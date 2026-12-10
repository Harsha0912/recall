import CoreGraphics
import CoreText
import Foundation
import Testing

@testable import RecallScreen

/// A white image to draw on.
private func canvas(width: Int, height: Int) throws -> CGContext {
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
    return context
}

/// Draws black lines of text on a white image, first line at the top.
private func image(lines: [String]) throws -> CGImage {
    try image(rows: lines.map { [$0] })
}

/// Draws rows of text, first row at the top. The pieces of a row sit 400
/// points apart, far enough that Vision reads them as separate lines.
private func image(rows: [[String]]) throws -> CGImage {
    let width = 900
    let height = 100 + rows.count * 80
    let context = try canvas(width: width, height: height)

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
    for (index, row) in rows.enumerated() {
        for (column, piece) in row.enumerated() {
            let ctLine = CTLineCreateWithAttributedString(
                NSAttributedString(string: piece, attributes: attributes)
            )
            // CoreGraphics puts y = 0 at the bottom, so the first row goes highest.
            context.textPosition = CGPoint(x: 40 + column * 400, y: height - 90 - index * 80)
            CTLineDraw(ctLine, context)
        }
    }
    return try #require(context.makeImage())
}

/// One at a time. A Vision request blocks its thread until it is done. With
/// three of these running at once, the whole test run hung on the CI runner.
@Suite(.serialized) struct OCRTextReaderTests {
    @Test func readsLinesTopToBottom() throws {
        let text = try OCRTextReader.text(in: image(lines: ["Hello world", "Good morning"]))
        #expect(text == "Hello world\nGood morning")
    }

    @Test func blankImageGivesEmptyText() throws {
        #expect(try OCRTextReader.text(in: image(lines: [])) == "")
    }

    @Test(arguments: [(1, 1), (2, 2), (2, 50), (50, 2)])
    func tinyImageGivesEmptyText(width: Int, height: Int) throws {
        let image = try #require(try canvas(width: width, height: height).makeImage())
        #expect(try OCRTextReader.text(in: image) == "")
    }

    @Test func readsARowLeftToRight() throws {
        let text = try OCRTextReader.text(in: image(rows: [["Password:", "Hunter2secret"]]))
        #expect(text == "Password: Hunter2secret")
    }
}
