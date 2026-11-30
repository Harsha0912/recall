import Foundation

public struct TimedWord: Equatable, Sendable {
    public var text: String
    public var start: TimeInterval
    public var end: TimeInterval

    public init(text: String, start: TimeInterval, end: TimeInterval) {
        self.text = text
        self.start = start
        self.end = end
    }
}

public enum TranscriptSegmentBuilder {
    public static let pauseSeconds: TimeInterval = 0.6
    public static let maximumSeconds: TimeInterval = 15

    public static func segments(from words: [TimedWord]) -> [TranscriptSegment] {
        var segments: [TranscriptSegment] = []
        var current: [TimedWord] = []

        func finishCurrent() {
            guard let first = current.first, let last = current.last else { return }
            let text = current.map(\.text).joined(separator: " ")
            segments.append(TranscriptSegment(start: first.start, end: last.end, text: text))
            current = []
        }

        for word in words where !word.text.isEmpty {
            if let previous = current.last, let first = current.first {
                let pause = word.start - previous.end
                let tooLong = word.end - first.start > maximumSeconds
                if pause >= pauseSeconds || endsSentence(previous.text) || tooLong {
                    finishCurrent()
                }
            }
            current.append(word)
        }
        finishCurrent()
        return segments
    }

    private static func endsSentence(_ word: String) -> Bool {
        guard let last = word.last else { return false }
        return last == "." || last == "?" || last == "!"
    }
}
