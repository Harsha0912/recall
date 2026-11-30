import Foundation
import RecallScreen

extension RecallQueries {
    /// Without `span`, the speech a minute either side of `at`.
    static let defaultContextSpan: TimeInterval = 60
    static let maxContextSpan: TimeInterval = 600
    static let maxContextSegments = 200

    /// What was going on at one time: the screen text on screen then, and
    /// what was said `span` seconds either side of it, in time order.
    ///
    /// The screen text is the last moment that started at most two seconds
    /// after `at`, because the visual record keeps a frame a second or two
    /// before the text read of the same screen is saved (`SegmentSaver`).
    public func context(_ parameters: QueryParameters) throws -> ContextResponse {
        try parameters.requireOnly(["at", "span"])
        guard let at = try parameters.time("at") else {
            throw APIError.badRequest("at is required: a time like 2026-11-28T14:30:00Z.")
        }
        let span = try contextSpan(parameters)
        let linkTime = at.addingTimeInterval(SegmentSaver.momentLinkAllowance)
        let moment = try database.moments.rowID(atOrBefore: linkTime).flatMap { rowID in
            try database.moments.moments(rowIDs: [rowID])[rowID]
        }
        let segments = try database.transcripts.segments(
            from: at.addingTimeInterval(-span),
            to: at.addingTimeInterval(span)
        )
        return ContextResponse(
            at: at,
            moment: moment.map(RecordEntry.init(moment:)),
            transcript: RecordPage(
                sorted: segments.map(RecordEntry.init(transcript:)),
                limit: Self.maxContextSegments
            )
        )
    }

    /// `span` in whole seconds, from 1 up to ten minutes.
    private func contextSpan(_ parameters: QueryParameters) throws -> TimeInterval {
        guard let text = try parameters.string("span") else { return Self.defaultContextSpan }
        guard let seconds = Int(text), seconds >= 1 else {
            throw APIError.badRequest("span must be a whole number of seconds, 1 or more.")
        }
        return min(TimeInterval(seconds), Self.maxContextSpan)
    }
}

/// The answer of `GET /v1/context`.
public struct ContextResponse: Codable, Equatable, Sendable {
    public var at: Date
    /// The screen text on screen at `at`, or nil when there is none before it.
    public var moment: RecordEntry?
    /// What was said around `at`, oldest first.
    public var transcript: RecordPage
}
