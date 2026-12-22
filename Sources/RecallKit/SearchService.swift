import Foundation
import RecallCore
import RecallEmbeddings
import RecallStorage

public struct SearchService: Sendable {
    static let candidateFactor = 3
    public static let weakMatchNote =
        "No close match. These are only the nearest by meaning and may be unrelated."

    private let database: RecallDatabase
    private let engine: (any EmbeddingEngine)?
    private let unavailableReason: String
    private let repeatedLines: RepeatedLines
    private let keptVectors: KeptVectors?

    public init(
        database: RecallDatabase,
        engine: (any EmbeddingEngine)?,
        unavailableReason: String = "Meaning search is off.",
        repeatedLines: RepeatedLines = RepeatedLines()
    ) {
        self.init(
            database: database,
            engine: engine,
            unavailableReason: unavailableReason,
            repeatedLines: repeatedLines,
            keptVectors: nil
        )
    }

    package init(
        database: RecallDatabase,
        engine: (any EmbeddingEngine)?,
        unavailableReason: String,
        repeatedLines: RepeatedLines,
        keptVectors: KeptVectors?
    ) {
        self.database = database
        self.engine = engine
        self.unavailableReason = unavailableReason
        self.repeatedLines = repeatedLines
        self.keptVectors = keptVectors
    }

    public func search(_ request: SearchRequest) async throws -> SearchResponse {
        var mode: SearchMode = request.phrase ? .keyword : request.mode
        var note: String?
        if mode != .keyword, engine == nil {
            guard mode == .hybrid else { throw SearchError.meaningUnavailable(unavailableReason) }
            mode = .keyword
            note = "Keyword search only. \(unavailableReason)"
        }
        var lists = ResultLists()
        if mode != .meaning {
            try addKeywordResults(for: request, to: &lists)
        }
        if mode != .keyword, let engine {
            do {
                var combined = lists
                try await addMeaningResults(for: request, engine: engine, to: &combined)
                let indexed = try database.embeddings.hasIndexedContent(model: engine.modelID)
                lists = combined
                if !indexed {
                    note = "Nothing is indexed for meaning search yet. Run `recall index run`."
                }
            } catch let error where mode == .hybrid && !(error is CancellationError) {
                try Task.checkCancellation()
                mode = .keyword
                note = "Keyword search only. Meaning search failed."
            }
        }
        let items = lists.fused(
            limit: request.limit,
            groupingSpeech: request.groupsRepeatedSpeech
        )
        if note == nil, lists.onlyWeakMatches(items) {
            note = Self.weakMatchNote
        }
        return SearchResponse(items: items, mode: mode, note: note)
    }

    private func addKeywordResults(for request: SearchRequest, to lists: inout ResultLists) throws {
        let candidates = request.limit * Self.candidateFactor
        let keywords =
            request.matchLastWordPrefix && !request.phrase ? request.query + "*" : request.query
        if request.searchesScreen {
            let hits = try database.moments.search(
                keywords,
                limit: candidates,
                app: request.app,
                since: request.since,
                until: request.until,
                mentioning: request.titleOrURLContains,
                phrase: request.phrase
            )
            lists.add(
                hits.map { (.screen($0.moment), $0.snippet) },
                foundBy: .keyword,
                query: request.phrase ? "" : request.query
            )
        }
        try Task.checkCancellation()
        if request.searchesAudio {
            let hits = try database.transcripts.search(
                keywords,
                limit: candidates,
                since: request.since,
                until: request.until,
                speaker: request.speaker,
                phrase: request.phrase
            )
            lists.add(
                hits.map { (.audio($0.record), $0.snippet) },
                foundBy: .keyword,
                query: request.phrase ? "" : request.query
            )
        }
    }

    private func addMeaningResults(
        for request: SearchRequest,
        engine: any EmbeddingEngine,
        to lists: inout ResultLists
    ) async throws {
        guard !request.query.trimmingCharacters(in: .whitespaces).isEmpty,
            let query = try await engine.embed([request.query], as: .query).first
        else { return }
        let floor = MeaningSearch.weakMatchFloor(model: engine.modelID)
        let search = MeaningSearch(
            store: database.embeddings,
            model: engine.modelID,
            kept: keptVectors
        )
        let candidates = request.limit * Self.candidateFactor
        let filter = request.vectorFilter
        if request.searchesScreen {
            let matches = try search.nearestMoments(to: query, filter: filter, limit: candidates)
            let moments = try database.moments.moments(rowIDs: matches.map(\.ownerID))
            let chrome = try repeatedLines.byApp(
                for: moments.values.filter { request.keeps($0) },
                in: database
            )
            let results = matches.compactMap { match -> (SearchItem.Source, String)? in
                guard let moment = moments[match.ownerID], request.keeps(moment) else {
                    return nil
                }
                if let floor, match.similarity < floor { lists.markWeak(.screen(moment)) }
                let chunks = EmbeddingText.chunks(
                    of: moment,
                    maxCharacters: engine.maxCharacters,
                    chrome: chrome[EmbeddingIndexer.appKey(moment)] ?? []
                )
                return (.screen(moment), Self.snippet(chunks, match.chunk))
            }
            lists.add(results, foundBy: .meaning)
        }
        if request.searchesAudio {
            let matches = try search.nearestTranscripts(
                to: query,
                filter: filter,
                limit: candidates
            )
            let records = try database.transcripts.segments(ids: matches.map(\.ownerID))
            let results = matches.compactMap { match -> (SearchItem.Source, String)? in
                guard let record = records[match.ownerID] else { return nil }
                if let floor, match.similarity < floor { lists.markWeak(.audio(record)) }
                let chunks = EmbeddingText.chunks(of: record, maxCharacters: engine.maxCharacters)
                return (.audio(record), Self.snippet(chunks, match.chunk))
            }
            lists.add(results, foundBy: .meaning)
        }
    }

    static func snippet(_ chunks: [String], _ index: Int) -> String {
        let picked = chunks.indices.contains(index) ? index : 0
        guard chunks.indices.contains(picked) else { return "" }
        let chunk = chunks[picked]
        let lines = chunk.split(separator: "\n", maxSplits: 1)
        let body = lines.count == 2 ? String(lines[1]) : chunk
        return body.count > 160 ? String(body.prefix(160)) + "…" : body
    }
}

public enum SearchError: Error, Equatable, CustomStringConvertible {
    case meaningUnavailable(String)

    public var description: String {
        switch self {
        case .meaningUnavailable(let reason): "Meaning search is not available. \(reason)"
        }
    }
}
