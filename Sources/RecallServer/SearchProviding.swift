import Foundation
import RecallKit
import RecallStorage

public protocol SearchProviding: Sendable {
    var supportedModes: [SearchMode] { get }

    var meaningNote: String? { get }

    func search(_ request: SearchRequest) async throws -> SearchReply

    func reading(_ database: RecallDatabase) -> any SearchProviding
}

extension SearchProviding {
    public var meaningNote: String? { nil }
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
