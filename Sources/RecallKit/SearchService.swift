import Foundation
import RecallCore
import RecallEmbeddings
import RecallStorage

/// The one search the CLI, and later the server, call.
///
/// It runs up to four searches, keyword and meaning over screen text and
/// over transcripts, and fuses their rankings with `RankFusion`. Keyword
/// search is the milestone 1 FTS5 search, unchanged.
///
///     let service = SearchService(database: database, engine: engine)
///     let response = try await service.search(SearchRequest(query: "flight to New York"))
public struct SearchService: Sendable {
    /// Each search fetches more than the final limit, so an item ranked
    /// fifth by keyword and fifth by meaning can still win the fusion.
    static let candidateFactor = 3

    private let database: RecallDatabase
    private let engine: (any EmbeddingEngine)?
    private let unavailableReason: String

    /// - Parameters:
    ///   - engine: The tier's embedding engine, or nil when there is none.
    ///     Hybrid requests then run as keyword searches.
    ///   - unavailableReason: The note shown when `engine` is nil.
    public init(
        database: RecallDatabase,
        engine: (any EmbeddingEngine)?,
        unavailableReason: String = "Meaning search is off."
    ) {
        self.database = database
        self.engine = engine
        self.unavailableReason = unavailableReason
    }

    public func search(_ request: SearchRequest) async throws -> SearchResponse {
        var mode = request.mode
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
                try await addMeaningResults(for: request, engine: engine, to: &lists)
                let counts = try database.embeddings.counts(model: engine.modelID)
                if counts.indexedMoments == 0, counts.indexedTranscripts == 0 {
                    note = "Nothing is indexed for meaning search yet. Run `recall index run`."
                }
            } catch let error where mode == .hybrid && !(error is CancellationError) {
                mode = .keyword
                note = "Keyword search only. Meaning search failed: \(error)"
            }
        }
        return SearchResponse(items: lists.fused(limit: request.limit), mode: mode, note: note)
    }

    private func addKeywordResults(for request: SearchRequest, to lists: inout ResultLists) throws {
        let candidates = request.limit * Self.candidateFactor
        if request.searchesScreen {
            let hits = try database.moments.search(
                request.query,
                limit: candidates,
                app: request.app,
                since: request.since,
                until: request.until
            )
            lists.add(hits.map { (.screen($0.moment), $0.snippet) }, foundBy: .keyword)
        }
        if request.searchesAudio {
            let hits = try database.transcripts.search(
                request.query,
                limit: candidates,
                since: request.since,
                until: request.until,
                speaker: request.speaker
            )
            lists.add(hits.map { (.audio($0.record), $0.snippet) }, foundBy: .keyword)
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
        let search = MeaningSearch(store: database.embeddings, model: engine.modelID)
        let candidates = request.limit * Self.candidateFactor
        let filter = request.vectorFilter
        if request.searchesScreen {
            let matches = try search.nearestMoments(to: query, filter: filter, limit: candidates)
            let moments = try database.moments.moments(rowIDs: matches.map(\.ownerID))
            let results = matches.compactMap { match -> (SearchItem.Source, String)? in
                guard let moment = moments[match.ownerID] else { return nil }
                let chunks = EmbeddingText.chunks(of: moment, maxCharacters: engine.maxCharacters)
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
                let chunks = EmbeddingText.chunks(of: record, maxCharacters: engine.maxCharacters)
                return (.audio(record), Self.snippet(chunks, match.chunk))
            }
            lists.add(results, foundBy: .meaning)
        }
    }

    /// The start of the chunk that matched, without the app and title line
    /// (the result already shows those).
    static func snippet(_ chunks: [String], _ index: Int) -> String {
        guard chunks.indices.contains(index) else { return "" }
        let lines = chunks[index].split(separator: "\n", maxSplits: 1)
        let body = lines.count == 2 ? String(lines[1]) : chunks[index]
        return body.count > 160 ? String(body.prefix(160)) + "…" : body
    }
}

/// Why a search could not run.
public enum SearchError: Error, Equatable, CustomStringConvertible {
    case meaningUnavailable(String)

    public var description: String {
        switch self {
        case .meaningUnavailable(let reason): "Meaning search is not available. \(reason)"
        }
    }
}
