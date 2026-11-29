import Foundation

/// Anything that can answer a search for the server.
///
/// Today `KeywordSearch` is the only one. The meaning search work adds a
/// `SearchService` that understands `mode=meaning`; once both are merged,
/// it conforms to this protocol and `LocalServer` passes it in instead.
/// The REST and MCP code does not change.
public protocol SearchProviding: Sendable {
    /// The modes this provider can run. The first one is the default.
    var supportedModes: [SearchMode] { get }

    func search(_ request: SearchRequest) throws -> [SearchResult]
}

/// How to match the words.
public enum SearchMode: String, CaseIterable, Codable, Sendable {
    /// Every word must appear, as typed.
    case keyword
    /// Finds text with a similar meaning, even with other words. Comes with
    /// meaning search.
    case meaning
}

/// Which records to look in.
public enum SearchKind: String, CaseIterable, Codable, Sendable {
    /// Screen text only.
    case screen
    /// Transcripts only.
    case audio
    /// Both.
    case all
}

/// One search, already checked.
public struct SearchRequest: Equatable, Sendable {
    public var query: String
    public var mode: SearchMode
    public var kind: SearchKind
    /// Only screen text from this app, by name or bundle ID.
    public var app: String?
    /// Only transcripts with this speaker label.
    public var speaker: String?
    public var since: Date?
    public var until: Date?
    public var limit: Int

    public init(
        query: String,
        mode: SearchMode = .keyword,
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
}

/// One search result. Screen results fill `app`, `windowTitle` and `url`;
/// audio results fill `speaker` and `stream`. Unset fields are left out of
/// the JSON.
public struct SearchResult: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case screen, audio
    }

    public var kind: Kind
    public var startedAt: Date
    public var endedAt: Date?
    /// A few words around the match, with matching words between `**`.
    public var snippet: String
    public var app: String?
    public var windowTitle: String?
    public var url: String?
    public var speaker: String?
    public var stream: String?

    public init(
        kind: Kind,
        startedAt: Date,
        endedAt: Date? = nil,
        snippet: String,
        app: String? = nil,
        windowTitle: String? = nil,
        url: String? = nil,
        speaker: String? = nil,
        stream: String? = nil
    ) {
        self.kind = kind
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.snippet = snippet
        self.app = app
        self.windowTitle = windowTitle
        self.url = url
        self.speaker = speaker
        self.stream = stream
    }
}
