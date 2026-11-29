import Foundation

/// One word an engine heard, with times in seconds from the start of the chunk.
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

/// Groups words into transcript segments of about one sentence.
///
/// Engines that give word times (Parakeet does) use this, so every engine
/// cuts segments the same way. Short segments matter for speaker labels: a
/// segment gets one speaker, so a segment that spans two people gets one of
/// them wrong. A new segment starts after a pause, after the end of a
/// sentence, or when a segment gets too long.
public enum TranscriptSegmentBuilder {
    /// A silence at least this long starts a new segment.
    public static let pauseSeconds: TimeInterval = 0.6
    /// No segment runs longer than this.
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
