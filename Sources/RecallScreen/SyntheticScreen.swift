import CoreGraphics
import CoreText
import Foundation

public struct SyntheticScreen: Sendable {
    public var width: Int
    public var height: Int
    public var displayID: UInt32

    private var fontSize: CGFloat { 26 * CGFloat(height) / 2_234 }
    private var lineHeight: CGFloat { fontSize * 1.4 }

    public init(width: Int, height: Int, displayID: UInt32 = 1) {
        self.width = width
        self.height = height
        self.displayID = displayID
    }

    public func frame(at seconds: Double, start: Date) -> ScreenFrame? {
        let phase = seconds.truncatingRemainder(dividingBy: 60)
        let cycle = Int(seconds / 60)
        let cursorOn = Int(seconds * 2) % 2 == 0
        var firstLine = cycle * 200
        var typed = 120
        switch phase {
        case ..<20: typed = Int(phase * 6)
        case ..<30: firstLine += Int((phase - 20) * 3)
        case ..<50: firstLine += 30
        default: firstLine += 1_000 + Int((phase - 50) / 2) * 100
        }
        guard
            let buffer = PixelBuffers.make(
                width: width,
                height: height,
                draw: { context in
                    draw(firstLine: firstLine, typed: typed, cursorOn: cursorOn, in: context)
                }
            )
        else {
            return nil
        }
        return ScreenFrame(
            pixelBuffer: buffer,
            capturedAt: start.addingTimeInterval(seconds),
            displayID: displayID
        )
    }

    private func draw(firstLine: Int, typed: Int, cursorOn: Bool, in context: CGContext) {
        let font = CTFontCreateWithName("Menlo" as CFString, fontSize, nil)
        let lineCount = Int(CGFloat(height) / lineHeight) - 1
        var cursorX: CGFloat = 0
        for row in 0..<lineCount {
            var text = Self.line(number: firstLine + row)
            if row == lineCount - 1 {
                text = String(Self.line(number: firstLine + row + 7).prefix(typed))
            }
            let attributed = NSAttributedString(
                string: text,
                attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String):
                        CGColor(gray: 0, alpha: 1),
                ]
            )
            let line = CTLineCreateWithAttributedString(attributed)
            let y = CGFloat(height) - lineHeight * CGFloat(row + 1)
            context.textPosition = CGPoint(x: fontSize, y: y)
            CTLineDraw(line, context)
            cursorX = fontSize + CTLineGetTypographicBounds(line, nil, nil, nil)
        }
        if cursorOn {
            context.setFillColor(gray: 0, alpha: 1)
            let y = CGFloat(height) - lineHeight * CGFloat(lineCount)
            context.fill(CGRect(x: cursorX + 2, y: y - 4, width: 2, height: fontSize + 4))
        }
    }

    static func line(number: Int) -> String {
        var generator = SplitMix(seed: UInt64(truncatingIfNeeded: number))
        var words: [String] = []
        let wordCount = 6 + Int(generator.next() % 10)
        for _ in 0..<wordCount {
            words.append(vocabulary[Int(generator.next() % UInt64(vocabulary.count))])
        }
        return words.joined(separator: " ")
    }

    private static let vocabulary = [
        "the", "screen", "record", "frame", "segment", "encrypted", "display", "window",
        "meeting", "notes", "budget", "review", "func", "let", "return", "async", "await",
        "database", "search", "moment", "October", "invoice", "design", "chart", "2026",
    ]
}

struct SplitMix {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
