import Foundation
import RecallEmbeddings
import RecallKit
import RecallStorage

public struct ServiceSearch: SearchProviding {
    private let database: RecallDatabase
    private let engine: (any EmbeddingEngine)?
    private let isReady: @Sendable () -> Bool
    private let unavailableReason: @Sendable () -> String
    package let repeatedLines = RepeatedLines()
    package let keptVectors: KeptVectors?

    public init(
        database: RecallDatabase,
        engine: (any EmbeddingEngine)?,
        isReady: @escaping @Sendable () -> Bool = { true },
        unavailableReason: @escaping @Sendable () -> String = { "Meaning search is off." }
    ) {
        self.init(
            database: database,
            engine: engine,
            isReady: isReady,
            unavailableReason: unavailableReason,
            keptVectors: KeptVectors()
        )
    }

    package init(
        database: RecallDatabase,
        engine: (any EmbeddingEngine)?,
        isReady: @escaping @Sendable () -> Bool = { true },
        unavailableReason: @escaping @Sendable () -> String,
        keptVectors: KeptVectors?
    ) {
        self.database = database
        self.engine = engine
        self.isReady = isReady
        self.unavailableReason = unavailableReason
        self.keptVectors = keptVectors
    }

    public func reading(_ database: RecallDatabase) -> any SearchProviding {
        ServiceSearch(
            database: database,
            engine: engine,
            isReady: isReady,
            unavailableReason: unavailableReason,
            keptVectors: nil
        )
    }

    public func forgetCopies() {
        keptVectors?.forget()
        repeatedLines.forget()
    }

    public func setKeepsCopies(_ keeps: Bool) {
        keptVectors?.setStopped(!keeps)
        repeatedLines.setStopped(!keeps)
    }

    public func endCopies() {
        keptVectors?.end()
        repeatedLines.end()
    }

    private var readyEngine: (any EmbeddingEngine)? { isReady() ? engine : nil }

    public var supportedModes: [SearchMode] {
        readyEngine == nil ? [.hybrid, .keyword] : [.hybrid, .keyword, .meaning]
    }

    public var meaningNote: String? {
        readyEngine == nil ? unavailableReason() : nil
    }

    public func search(_ request: SearchRequest) async throws -> SearchReply {
        let answer: SearchResponse
        do {
            answer = try await localSearch(request)
        } catch let error as SearchError {
            throw APIError.badRequest(error.description)
        }
        return SearchReply(
            mode: answer.mode,
            results: answer.items.map { item in
                var result = Self.result(item)
                if request.answerLines, case .screen(let moment) = item.source,
                    let lines = AnswerLines.excerpt(
                        of: moment.text,
                        for: request.query,
                        preserving: item.snippet
                    )
                {
                    result.snippet = lines
                }
                return result
            },
            note: answer.note
        )
    }

    public func localSearch(_ request: SearchRequest) async throws -> SearchResponse {
        try Task.checkCancellation()
        let service = SearchService(
            database: database,
            engine: readyEngine,
            unavailableReason: unavailableReason(),
            repeatedLines: repeatedLines,
            keptVectors: keptVectors
        )
        let answer = try await service.search(request)
        try Task.checkCancellation()
        return answer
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
    public static func installed(database: RecallDatabase, dataDirectory: URL) -> ServiceSearch {
        let setup = try? MeaningSetup.load(dataDirectory: dataDirectory)
        return ServiceSearch(
            database: database,
            engine: setup?.installedEngine(),
            unavailableReason: { setup?.unavailableReason ?? "Meaning search is off." },
            keptVectors: nil
        )
    }
}
