import Foundation
import RecallCore
import RecallStorage

public struct RecordEntry: Codable, Equatable, Sendable {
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

public struct TimelinePage: Codable, Equatable, Sendable {
    public var entries: [RecordEntry]
    public var hasMore: Bool
    public var nextUntil: Date?

    init(newestFirst all: [RecordEntry], limit: Int) {
        entries = Array(all.prefix(limit))
        hasMore = all.count > limit
        // JSON times drop fractions of a second, so round up to keep the next entry in range.
        let next = hasMore ? all[limit].startedAt.timeIntervalSince1970 : nil
        nextUntil = next.map { Date(timeIntervalSince1970: $0.rounded(.down) + 1) }
    }
}

public struct SearchResponse: Codable, Equatable, Sendable {
    public var mode: SearchMode
    public var results: [SearchResult]
    public var note: String?

    public init(mode: SearchMode, results: [SearchResult], note: String? = nil) {
        self.mode = mode
        self.results = results
        self.note = note
    }
}

public struct DigestResponse: Codable, Equatable, Sendable {
    public var date: String
    public var markdown: String
}
