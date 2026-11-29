import Foundation
import RecallCore
import RecallStorage

/// How `SearchService` looks for matches.
public enum SearchMode: String, CaseIterable, Sendable, Codable {
    /// Keyword and meaning results, fused into one list.
    case hybrid
    /// Every typed word must appear (the milestone 1 search).
    case keyword
    /// Nearest by meaning only, even with no shared word.
    case meaning
}

/// Which saved history to search.
public enum SearchKind: String, CaseIterable, Sendable, Codable {
    /// Screen text (moments).
    case screen
    /// What was said (transcript segments).
    case audio
    case all
}

/// One search: the words and every filter.
///
/// `app` only applies to screen text and `speaker` only to audio, so setting
/// one of them leaves the other kind out.
public struct SearchRequest: Equatable, Sendable {
    public var query: String
    public var mode: SearchMode
    public var kind: SearchKind
    public var app: String?
    public var speaker: String?
    public var since: Date?
    public var until: Date?
    public var limit: Int

    public init(
        query: String,
        mode: SearchMode = .hybrid,
        kind: SearchKind = .all,
        app: String? = nil,
        speaker: String? = nil,
        since: Date? = nil,
        until: Date? = nil,
        limit: Int = 20
    ) {
        self.query = query
        self.mode = mode
        self.kind = kind
        self.app = app
        self.speaker = speaker
        self.since = since
        self.until = until
        self.limit = limit
    }

    var searchesScreen: Bool { kind != .audio && speaker == nil }
    var searchesAudio: Bool { kind != .screen && app == nil }

    var vectorFilter: VectorFilter {
        VectorFilter(app: app, speaker: speaker, since: since, until: until)
    }
}

/// One result: a moment or a transcript segment, with a short snippet.
public struct SearchItem: Equatable, Sendable {
    public enum Source: Equatable, Sendable {
        case screen(Moment)
        case audio(TranscriptRecord)
    }

    public var source: Source
    /// A few words of the text. Keyword matches sit between `**` marks.
    public var snippet: String
    /// Higher is better. Only meaningful for ordering one response.
    public var score: Double
    /// Which searches found it: keyword, meaning or both.
    public var foundBy: Set<SearchMode>

    public init(source: Source, snippet: String, score: Double, foundBy: Set<SearchMode>) {
        self.source = source
        self.snippet = snippet
        self.score = score
        self.foundBy = foundBy
    }

    /// When it happened: a moment's start, or when the speech started.
    public var time: Date {
        switch source {
        case .screen(let moment): moment.timestamp
        case .audio(let record): record.startedAt
        }
    }
}

/// What a search returned, and what mode it really ran in.
public struct SearchResponse: Equatable, Sendable {
    public var items: [SearchItem]
    /// The mode used. A hybrid request runs as keyword when no model is
    /// available.
    public var mode: SearchMode
    /// One line to show above the results, such as why meaning search was off.
    public var note: String?

    public init(items: [SearchItem], mode: SearchMode, note: String? = nil) {
        self.items = items
        self.mode = mode
        self.note = note
    }
}
