import Foundation
import RecallKit

extension RecallQueries {
    static let callMatchSeconds: TimeInterval = 300

    func callRange(_ parameters: QueryParameters) throws -> (since: Date, until: Date)? {
        guard let text = try parameters.string("call") else { return nil }
        let others = ["since", "until", "conversations"]
        guard try others.allSatisfy({ try parameters.string($0) == nil }) else {
            throw APIError.badRequest("Use call alone, not with since, until or conversations.")
        }
        guard let asked = try parameters.time("call") else { return nil }
        let window = TimeInterval(3_600 * Self.callLeadInHours)
        let from = asked.addingTimeInterval(-window)
        let to = asked.addingTimeInterval(window)
        let spans = CallSpanDetector.spans(
            moments: try database.moments.moments(from: from, to: to, withText: false),
            transcripts: try database.transcripts.segments(from: from, to: to, withTextOnly: true),
            minimumSpeech: 0
        )
        func distance(_ span: CallSpan) -> TimeInterval {
            abs(span.start.timeIntervalSince(asked))
        }
        let near = spans.indices.filter {
            spans[$0].speechSeconds >= CallSpanDetector.defaultMinimumSpeech
                && distance(spans[$0]) <= Self.callMatchSeconds
        }
        let minute = asked..<asked.addingTimeInterval(60)
        let matches =
            text.wholeMatch(of: /[0-9]{1,2}:[0-9]{2}/) == nil
            ? [] : near.filter { minute.contains(spans[$0].start) }
        guard matches.count <= 1 else {
            throw APIError.badRequest(
                "Multiple calls start at \(text). Use an ISO time with seconds."
            )
        }
        guard
            let index = matches.first ?? near.min(by: { distance(spans[$0]) < distance(spans[$1]) })
        else {
            throw APIError.badRequest(
                "No call starts within 5 min of call=\(text). "
                    + "Use the start time from Last call in get_current_context."
            )
        }
        let span = spans[index]
        let end = Date(timeIntervalSince1970: span.end.timeIntervalSince1970.rounded(.down) + 1)
        let nextStart = spans.dropFirst(index + 1).first?.start ?? to
        return (span.start, min(end, nextStart, to))
    }

    static func callPageNote(until: Date) -> String {
        let seconds = until.timeIntervalSince1970
        let style = Date.ISO8601FormatStyle(
            includingFractionalSeconds: seconds != seconds.rounded()
        )
        return
            "More of this call. Next: since=nextSince, until=\(until.ISO8601Format(style)), same speaker."
    }
}
