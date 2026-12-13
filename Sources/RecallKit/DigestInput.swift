import Foundation
import RecallCore

public enum DigestInput {
    public static let maximumCharacters = 12_000

    static let cutNote = "(The rest of the day was cut to fit.)"

    public struct Speech: Equatable, Sendable {
        public var time: Date
        public var stream: AudioStream
        public var speaker: String?
        public var text: String

        public init(time: Date, speaker: String?, text: String, stream: AudioStream = .mic) {
            self.time = time
            self.stream = stream
            self.speaker = speaker
            self.text = text
        }
    }

    static let speechLineLimit = 240
    static let speechLinesPerHour = 12

    public static func text(
        for moments: [Moment],
        speech: [Speech] = [],
        calendar: Calendar = .current,
        maximumCharacters: Int = maximumCharacters
    ) -> String {
        guard maximumCharacters > 0 else { return "" }
        if !speech.isEmpty {
            return DigestEvidence(speech, calendar: calendar, limit: maximumCharacters).input
        }
        let screen = DigestScreenActivity(moments, calendar: calendar)
        let lines = [screen.summary] + screen.highlights
        let whole = lines.joined(separator: "\n")
        guard whole.count > maximumCharacters else { return whole }
        guard maximumCharacters >= cutNote.count else { return "" }
        var kept: [String] = []
        var used = cutNote.count
        for line in lines {
            used += line.count + 1
            guard used <= maximumCharacters else { break }
            kept.append(line)
        }
        return (kept + [cutNote]).joined(separator: "\n")
    }
}
