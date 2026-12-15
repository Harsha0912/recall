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
            transcripts: try database.transcripts.segments(from: from, to: to, withTextOnly: true)
        )
        func distance(_ span: CallSpan) -> TimeInterval {
            abs(span.start.timeIntervalSince(asked))
        }
        let near = spans.filter { distance($0) <= Self.callMatchSeconds }
        guard let span = near.min(by: { distance($0) < distance($1) }) else {
            throw APIError.badRequest(
                "No call starts within 5 min of call=\(text). "
                    + "Use the start time from Last call in get_current_context."
            )
        }
        let end = span.end.timeIntervalSince1970.rounded(.down) + 1
        return (span.start, Date(timeIntervalSince1970: end))
    }

    static func callPageNote(until: Date) -> String {
        "More of this call. Next: since=nextSince, until=\(until.ISO8601Format()), same speaker."
    }
}
