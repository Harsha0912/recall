import Foundation
import RecallEmbeddings
import RecallKit
import RecallStorage

/// The server's search: the same `SearchService` that `recall search` runs,
/// so the REST endpoint, the MCP tool and the CLI find the same things.
///
/// RecallServer has its own request and result types, which are its JSON
/// shape, so this file turns them into RecallKit's and back.
public struct ServiceSearch: SearchProviding {
    private let database: RecallDatabase
    private let engine: (any EmbeddingEngine)?
    private let isReady: @Sendable () -> Bool
    private let unavailableReason: @Sendable () -> String

    /// - Parameters:
    ///   - engine: The tier's embedding engine, or nil without one.
    ///   - isReady: Whether the engine's model is on disk. The app shares one
    ///     engine with the indexer, which downloads the model; until it has,
    ///     searches run as keyword instead of waiting for the download.
    ///   - unavailableReason: The note shown when meaning search is off.
    public init(
        database: RecallDatabase,
        engine: (any EmbeddingEngine)?,
        isReady: @escaping @Sendable () -> Bool = { true },
        unavailableReason: @escaping @Sendable () -> String = { "Meaning search is off." }
    ) {
        self.database = database
        self.engine = engine
        self.isReady = isReady
        self.unavailableReason = unavailableReason
    }

    private var readyEngine: (any EmbeddingEngine)? { isReady() ? engine : nil }

    public var supportedModes: [SearchMode] {
        readyEngine == nil ? [.hybrid, .keyword] : [.hybrid, .keyword, .meaning]
    }

    public var meaningNote: String? {
        readyEngine == nil ? unavailableReason() : nil
    }

    public func search(_ request: SearchRequest) async throws -> SearchResponse {
        let service = SearchService(
            database: database,
            engine: readyEngine,
            unavailableReason: unavailableReason()
        )
        let answer: RecallKit.SearchResponse
        do {
            answer = try await service.search(Self.serviceRequest(request))
        } catch let error as SearchError {
            throw APIError.badRequest(error.description)
        }
        return SearchResponse(
            mode: SearchMode(rawValue: answer.mode.rawValue) ?? .keyword,
            results: answer.items.map(Self.result),
            note: answer.note
        )
    }

    static func serviceRequest(_ request: SearchRequest) -> RecallKit.SearchRequest {
        RecallKit.SearchRequest(
            query: request.query,
            mode: RecallKit.SearchMode(rawValue: request.mode.rawValue) ?? .hybrid,
            kind: RecallKit.SearchKind(rawValue: request.kind.rawValue) ?? .all,
            app: request.app,
            speaker: request.speaker,
            since: request.since,
            until: request.until,
            limit: request.limit
        )
    }

    static func result(_ item: SearchItem) -> SearchResult {
        switch item.source {
        case .screen(let moment):
            SearchResult(
                kind: .screen,
                startedAt: moment.timestamp,
                endedAt: moment.updatedAt,
                snippet: item.snippet,
                app: moment.appName,
                windowTitle: moment.windowTitle,
                url: moment.url
            )
        case .audio(let record):
            SearchResult(
                kind: .audio,
                startedAt: record.startedAt,
                endedAt: record.endedAt,
                snippet: item.snippet,
                speaker: record.speaker,
                stream: record.stream.rawValue
            )
        }
    }
}

extension ServiceSearch {
    /// The search `recall server run` and `recall mcp` use: the model only
    /// if it is already downloaded, so a search never starts a download.
    public static func installed(database: RecallDatabase, dataDirectory: URL) -> ServiceSearch {
        let setup = try? MeaningSetup.load(dataDirectory: dataDirectory)
        return ServiceSearch(
            database: database,
            engine: setup?.installedEngine(),
            unavailableReason: { setup?.unavailableReason ?? "Meaning search is off." }
        )
    }
}
