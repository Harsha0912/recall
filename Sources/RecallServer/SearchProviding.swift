import Foundation

public protocol SearchProviding: Sendable {
    var supportedModes: [SearchMode] { get }

    var meaningNote: String? { get }

    func search(_ request: SearchRequest) async throws -> SearchResponse
}

extension SearchProviding {
    public var meaningNote: String? { nil }
}

public enum SearchMode: String, CaseIterable, Codable, Sendable {
    case hybrid
    case keyword
    case meaning
}

public enum SearchKind: String, CaseIterable, Codable, Sendable {
    case screen
    case audio
    case all
}

public struct SearchRequest: Equatable, Sendable {
    public var query: String
    public var mode: SearchMode
    public var kind: SearchKind
    public var app: String?
    public var speaker: String?
    public var since: Date?
    public var until: Date?
    public var limit: Int
    public var titleOrURLContains: String?

    public init(
        query: String,
        mode: SearchMode = .keyword,
        kind: SearchKind = .all,
        app: String? = nil,
        speaker: String? = nil,
        since: Date? = nil,
        until: Date? = nil,
        limit: Int = 20,
        titleOrURLContains: String? = nil
    ) {
        self.query = query
        self.mode = mode
        self.kind = kind
        self.app = app
        self.speaker = speaker
        self.since = since
        self.until = until
        self.limit = limit
        self.titleOrURLContains = titleOrURLContains
    }
}

public struct SearchResult: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case screen, audio
    }

    public var kind: Kind
    public var startedAt: Date
    public var endedAt: Date?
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
