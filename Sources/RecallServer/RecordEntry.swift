import Foundation
import RecallCore
import RecallStorage

/// One moment of screen text or one transcript segment, as the timeline
/// and transcript endpoints return it. Unset fields are left out of the JSON.
public struct RecordEntry: Codable, Equatable, Sendable {
    /// Long screen text is cut to this many characters, so one busy page
    /// cannot make a response huge. `truncated` says when that happened.
    public static let maxTextLength = 2_000

    public var kind: SearchResult.Kind
    public var startedAt: Date
    public var endedAt: Date?
    public var text: String
    public var truncated: Bool?
    public var app: String?
    public var windowTitle: String?
    public var url: String?
    public var speaker: String?
    public var stream: String?

    init(moment: Moment) {
        kind = .screen
        startedAt = moment.timestamp
        endedAt = moment.updatedAt
        text = String(moment.text.prefix(Self.maxTextLength))
        truncated = moment.text.count > Self.maxTextLength ? true : nil
        app = moment.appName
        windowTitle = moment.windowTitle
        url = moment.url
    }

    init(transcript: TranscriptRecord) {
        kind = .audio
        startedAt = transcript.startedAt
        endedAt = transcript.endedAt
        text = transcript.text
        speaker = transcript.speaker
        stream = transcript.stream.rawValue
    }
}

/// A list of entries in time order, oldest first. When there were more than
/// `limit`, `hasMore` is true and `nextSince` is the time to ask from next.
/// Entries that start at exactly that time come back again on the next page.
public struct RecordPage: Codable, Equatable, Sendable {
    public var entries: [RecordEntry]
    public var hasMore: Bool
    public var nextSince: Date?

    init(sorted all: [RecordEntry], limit: Int) {
        entries = Array(all.prefix(limit))
        hasMore = all.count > limit
        nextSince = hasMore ? all[limit].startedAt : nil
    }
}

/// The response of `GET /v1/search` and the `search` tool.
public struct SearchResponse: Codable, Equatable, Sendable {
    /// The mode that really ran. A hybrid search without a model is keyword.
    public var mode: SearchMode
    public var results: [SearchResult]
    /// Why the search ran differently than asked, such as no model yet.
    public var note: String?

    public init(mode: SearchMode, results: [SearchResult], note: String? = nil) {
        self.mode = mode
        self.results = results
        self.note = note
    }
}

/// The response of `GET /v1/digest` and the `get_digest` tool.
public struct DigestResponse: Codable, Equatable, Sendable {
    public var date: String
    public var markdown: String
}
