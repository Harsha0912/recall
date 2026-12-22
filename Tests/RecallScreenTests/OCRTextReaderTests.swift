import CoreGraphics
import CoreText
import Foundation
import Testing

@testable import RecallScreen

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

private func image(lines: [String]) throws -> CGImage {
    try image(rows: lines.map { [$0] })
}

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
            context.textPosition = CGPoint(x: 40 + column * 400, y: height - 90 - index * 80)
            CTLineDraw(ctLine, context)
        }
    }
    return try #require(context.makeImage())
}

private struct ReadTookTooLong: Error {}

private final class FirstAnswer: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: CheckedContinuation<String, any Error>?

    init(_ waiting: CheckedContinuation<String, any Error>) {
        self.waiting = waiting
    }

    func send(_ answer: Result<String, any Error>) {
        let first = lock.withLock {
            defer { waiting = nil }
            return waiting
        }
        first?.resume(with: answer)
    }
}

private func onItsOwnQueue(
    limit: TimeInterval = 120,
    _ read: @escaping @Sendable () throws -> String
) async throws -> String {
    try await withCheckedThrowingContinuation { continuation in
        let answer = FirstAnswer(continuation)
        DispatchQueue(label: "recall.tests.read-picture").async {
            answer.send(Result { try read() })
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + limit) {
            answer.send(.failure(ReadTookTooLong()))
        }
    }
}

@Suite(.serialized) struct OCRTextReaderTests {
    @Test func readsLinesTopToBottom() async throws {
        let picture = try image(lines: ["Hello world", "Good morning"])
        let text = try await onItsOwnQueue { try OCRTextReader.text(in: picture) }
        #expect(text == "Hello world\nGood morning")
    }

    @Test func blankImageGivesEmptyText() async throws {
        let picture = try image(lines: [])
        let text = try await onItsOwnQueue { try OCRTextReader.text(in: picture) }
        #expect(text == "")
    }

    @Test(arguments: [(1, 1), (2, 2), (2, 50), (50, 2)])
    func tinyImageGivesEmptyText(width: Int, height: Int) throws {
        let image = try #require(try canvas(width: width, height: height).makeImage())
        #expect(try OCRTextReader.text(in: image) == "")
    }

    @Test func readsARowLeftToRight() async throws {
        let picture = try image(rows: [["Password:", "Hunter2secret"]])
        let text = try await onItsOwnQueue { try OCRTextReader.text(in: picture) }
        #expect(text == "Password: Hunter2secret")
    }

    @Test func aReadThatNeverEndsFailsAtItsLimit() async {
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        await #expect(throws: ReadTookTooLong.self) {
            try await onItsOwnQueue(limit: 0.1) {
                release.wait()
                return "late"
            }
        }
    }
}
