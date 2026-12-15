import Foundation
import RecallCore
import RecallKit
import RecallStorage

enum OpenThreadFinder {
    static let lineLimit = 5
    static let byteLimit = 1_000
    static let minimumWords = 4

    struct OpenThread: Equatable {
        var at: Date
        var line: String
    }

    private static let promises = [
        "i'll", "i will", "let me", "we should", "can you", "send", "follow up", "next step",
    ].map(Self.words)
    private static let smallTalk = [
        "how are you", "how's it going", "can you hear me", "can you see my screen",
        "are you there",
    ].map(Self.words)
    private static let tags = ["right", "okay", "ok", "yeah", "huh", "you know"].map(Self.words)
    private static let redactor = Redactor()

    static func note(
        speech: [TranscriptRecord],
        moments: [Moment] = [],
        searches: [WebSearchList.Search] = [],
        timeZone: TimeZone
    ) -> String {
        let clock = DayRecap.clockFormatter(timeZone)
        let threads =
            spoken(speech, clock: clock)
            + unansweredErrors(moments, searches: searches, clock: clock)
        return note(threads, timeZone: timeZone)
    }

    static func note(_ threads: [OpenThread], timeZone: TimeZone) -> String {
        let newest = threads.sorted { first, second in
            first.at != second.at ? first.at > second.at : first.line < second.line
        }.map(\.line)
        guard !newest.isEmpty else {
            return "No follow-up candidates matched the rules in that time."
        }
        let header =
            "Possible follow-ups, newest first, times in \(timeZone.identifier). "
            + "Verify what remains open. Check get_transcript before attributing a commitment "
            + "to anyone based on a speaker label."
        var shown = Array(newest.prefix(lineLimit))
        func text() -> String {
            let more = newest.count - shown.count
            let tail = more > 0 ? ["\(more) more left out."] : []
            return ([header] + shown + tail).joined(separator: "\n")
        }
        while !shown.isEmpty, text().utf8.count > byteLimit {
            shown.removeLast()
        }
        return text()
    }

    static func spoken(_ segments: [TranscriptRecord], clock: DateFormatter) -> [OpenThread] {
        var seen: Set<[String]> = []
        var found: [OpenThread] = []
        for segment in segments.sorted(by: { $0.startedAt > $1.startedAt }) {
            let stream = segment.stream.rawValue
            let who = segment.speaker.map { "\(DayRecap.oneLine($0)) (\(stream))" } ?? stream
            let time = clock.string(from: segment.startedAt)
            for sentence in sentences(redactor.redact(segment.text)) {
                guard isOpen(sentence), seen.insert(words(sentence)).inserted else { continue }
                let line = "\(time) \(who): \"\(DayRecap.oneLine(sentence))\""
                found.append(OpenThread(at: segment.startedAt, line: line))
            }
        }
        return found
    }

    static func isOpen(_ text: String) -> Bool {
        let said = words(text)
        guard said.count >= minimumWords, !smallTalk.contains(where: { has(said, $0) }) else {
            return false
        }
        if promises.contains(where: { has(said, $0) }) {
            return true
        }
        let asked = text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?")
        return asked && !tags.contains { said.suffix($0.count).elementsEqual($0) }
    }

    static func unansweredErrors(
        _ moments: [Moment],
        searches: [WebSearchList.Search],
        clock: DateFormatter
    ) -> [OpenThread] {
        let oldestFirst = searches.sorted { $0.searchedAt < $1.searchedAt }
        let dwell = DwellEstimator.seconds(for: moments)
        var firstSeen: [String: Date] = [:]
        var lastSeen: [String: Moment] = [:]
        for moment in moments {
            for error in ErrorLineDetector.errors(in: moment.text, title: moment.windowTitle) {
                firstSeen[error] = min(firstSeen[error] ?? moment.timestamp, moment.timestamp)
                if (lastSeen[error]?.timestamp ?? .distantPast) < moment.timestamp {
                    lastSeen[error] = moment
                }
            }
        }
        return lastSeen.compactMap { error, moment in
            guard let start = firstSeen[error],
                RecallQueries.searchLines(after: start, in: oldestFirst).isEmpty,
                RecallQueries.readingLine(after: start, moments: moments, dwell: dwell) == nil
            else { return nil }
            let line =
                "\(clock.string(from: moment.timestamp)) \(DayRecap.oneLine(moment.appName)) "
                + "error, first seen at \(clock.string(from: start)). "
                + "No search or minute on one page found in available records "
                + "within 10 min of first sighting: "
                + DayRecap.oneLine(redactor.redact(error))
            return OpenThread(at: moment.timestamp, line: line)
        }
    }

    static func sentences(_ text: String) -> [String] {
        var found: [[Substring]] = [[]]
        for token in text.split(whereSeparator: \.isWhitespace) {
            found[found.count - 1].append(token)
            if let last = token.last, ".!?".contains(last) {
                found.append([])
            }
        }
        return found.filter { !$0.isEmpty }.map { $0.joined(separator: " ") }
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            .split { !($0.isLetter || $0.isNumber || $0 == "'") }
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "'")) }
            .filter { !$0.isEmpty }
    }

    private static func has(_ said: [String], _ phrase: [String]) -> Bool {
        guard said.count >= phrase.count else { return false }
        return (0...(said.count - phrase.count)).contains { start in
            said[start..<start + phrase.count].elementsEqual(phrase)
        }
    }
}
