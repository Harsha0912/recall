import Foundation
import RecallCore
import RecallEmbeddings
import RecallStorage

public struct SearchService: Sendable {
    static let candidateFactor = 3
    static let speechLead: Float = 0.03
    public static let weakMatchNote =
        "No close match. These are only the nearest by meaning and may be unrelated."

    private let database: RecallDatabase
    private let engine: (any EmbeddingEngine)?
    private let unavailableReason: String
    private let repeatedLines: RepeatedLines

    public init(
        database: RecallDatabase,
        engine: (any EmbeddingEngine)?,
        unavailableReason: String = "Meaning search is off.",
        repeatedLines: RepeatedLines = RepeatedLines()
    ) {
        self.database = database
        self.engine = engine
        self.unavailableReason = unavailableReason
        self.repeatedLines = repeatedLines
    }

    public func search(_ request: SearchRequest) async throws -> SearchResponse {
        var mode: SearchMode = request.phrase ? .keyword : request.mode
        var note: String?
        if mode != .keyword, engine == nil {
            guard mode == .hybrid else { throw SearchError.meaningUnavailable(unavailableReason) }
            mode = .keyword
            note = "Keyword search only. \(unavailableReason)"
        }
        let time = Self.time(in: request)
        let asked = Self.narrowed(request, to: time)
        var lists = ResultLists()
        var used = asked
        var respelling: Respelling?
        if mode != .meaning {
            try addKeywordResults(for: request, narrowedTo: time, as: asked, to: &lists)
        }
        if mode != .keyword, let engine {
            do {
                var combined = lists
                var better: Respelling?
                if mode == .hybrid, lists.keywordMatches < SpellingRepair.enoughMatches {
                    better = try await SpellingRepair(database: database, engine: engine)
                        .respelling(of: asked.query, stillTyping: asked.matchLastWordPrefix)
                }
                var closer = asked
                if let better {
                    closer.query = better.query
                    for (hits, words) in try keywordHits(for: closer) {
                        combined.add(hits, foundBy: .keyword, query: words, rank: .next)
                    }
                }
                try await addMeaningResults(for: closer, engine: engine, to: &combined)
                let indexed = try database.embeddings.hasIndexedContent(model: engine.modelID)
                lists = combined
                respelling = better
                used = closer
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
            groupingSpeech: request.groupsRepeatedSpeech,
            query: used.query
        )
        if items.isEmpty, time != nil {
            var anyTime = request
            anyTime.readsTimes = false
            return try await search(anyTime)
        }
        var response = SearchResponse(items: items, mode: mode, note: note)
        guard note == nil else { return response }
        if lists.onlyWeakMatches(items) {
            response.note = Self.weakMatchNote
            return response
        }
        response.respelledQuery = items.isEmpty ? nil : respelling?.query
        response.searchedTime = time.map { $0.since..<$0.until }
        let notes = [time.map { Self.note(for: $0, items) }, respelling?.note].compactMap { $0 }
        if !items.isEmpty, !notes.isEmpty { response.note = notes.joined(separator: " ") }
        return response
    }

    private static func time(in request: SearchRequest) -> SpokenTime? {
        guard request.readsTimes, request.mode == .hybrid, !request.phrase, request.since == nil,
            request.until == nil
        else { return nil }
        return SpokenTime(in: request.query, now: request.askedAt ?? Date(), zone: .current)
    }

    private static func narrowed(_ request: SearchRequest, to time: SpokenTime?) -> SearchRequest {
        guard let time else { return request }
        var asked = request
        asked.since = time.since
        asked.until = time.until
        if time.hasSubject { asked.query = time.rest }
        return asked
    }

    private static func note(for time: SpokenTime, _ items: [SearchItem]) -> String {
        let format = Date.IntervalFormatStyle(date: .abbreviated, time: .shortened)
        let said = (time.since..<time.until).formatted(format)
        return items.allSatisfy { time.contains($0.time) }
            ? "Showing \(said)." : "Nearest to \(said)."
    }

    private typealias Hits = [(SearchItem.Source, String)]

    private func addKeywordResults(
        for request: SearchRequest,
        narrowedTo time: SpokenTime?,
        as asked: SearchRequest,
        to lists: inout ResultLists
    ) throws {
        let typed = try keywordHits(for: request)
        guard let time else {
            for (hits, words) in typed { lists.add(hits, foundBy: .keyword, query: words) }
            return
        }
        let inside = time.hasSubject ? try keywordHits(for: asked) : []
        let isInside = { (hit: (SearchItem.Source, String)) in time.contains(Self.time(of: hit.0)) }
        for (hits, words) in typed {
            let first = time.couldBeText ? hits : hits.filter(isInside)
            lists.add(first, foundBy: .keyword, query: words)
        }
        for (hits, words) in inside {
            lists.add(
                hits,
                foundBy: .keyword,
                query: words,
                rank: time.couldBeText ? .next : .first
            )
        }
        guard !lists.hasKeywordMatches else { return }
        var anyTime = request
        anyTime.query = asked.query
        let outside = time.hasSubject ? try keywordHits(for: anyTime) : []
        let nearest = (typed + outside).flatMap(\.0).enumerated().sorted {
            (time.distance(to: Self.time(of: $0.element.0)), $0.offset)
                < (time.distance(to: Self.time(of: $1.element.0)), $1.offset)
        }
        lists.add(nearest.map(\.element), foundBy: .keyword, rank: .other)
    }

    private static func time(of source: SearchItem.Source) -> Date {
        switch source {
        case .screen(let moment): moment.timestamp
        case .audio(let record): record.startedAt
        }
    }

    private func keywordHits(for request: SearchRequest) throws -> [(Hits, String)] {
        let candidates = Self.candidates(for: request)
        let keywords =
            request.matchLastWordPrefix && !request.phrase ? request.query + "*" : request.query
        let words = request.phrase ? "" : request.query
        var found: [(Hits, String)] = []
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
            found.append((hits.map { (.screen($0.moment), $0.snippet) }, words))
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
            found.append((hits.map { (.audio($0.record), $0.snippet) }, words))
        }
        return found
    }

    static func candidates(for request: SearchRequest) -> Int {
        max(request.limit * candidateFactor, request.limit * 2 + 40)
    }

    typealias Found = (similarity: Float, source: SearchItem.Source)

    private func addMeaningResults(
        for request: SearchRequest,
        engine: any EmbeddingEngine,
        to lists: inout ResultLists
    ) async throws {
        guard !request.query.trimmingCharacters(in: .whitespaces).isEmpty,
            let query = try await engine.embed([request.query], as: .query).first
        else { return }
        let floor = MeaningSearch.weakMatchFloor(model: engine.modelID)
        let search = MeaningSearch(store: database.embeddings, model: engine.modelID)
        let candidates = Self.candidates(for: request)
        let filter = request.vectorFilter
        var screens: [Found] = []
        var speech: [Found] = []
        if request.searchesScreen {
            let matches = try search.nearestMoments(to: query, filter: filter, limit: candidates)
            let moments = try database.moments.moments(rowIDs: matches.map(\.ownerID))
            let chrome = try repeatedLines.byApp(
                for: moments.values.filter { request.keeps($0) },
                in: database
            )
            screens = matches.compactMap { match in
                guard let moment = moments[match.ownerID], request.keeps(moment) else {
                    return nil
                }
                if let floor, match.similarity < floor { lists.markWeak(.screen(moment)) }
                lists.describe(.screen(moment)) {
                    let chunks = EmbeddingText.chunks(
                        of: moment,
                        maxCharacters: engine.maxCharacters,
                        chrome: chrome[EmbeddingIndexer.appKey(moment)] ?? []
                    )
                    return Self.snippet(chunks, match.chunk)
                }
                return (match.similarity, .screen(moment))
            }
        }
        if request.searchesAudio {
            let matches = try search.nearestTranscripts(
                to: query,
                filter: filter,
                limit: candidates
            )
            let records = try database.transcripts.segments(ids: matches.map(\.ownerID))
            speech = matches.compactMap { match in
                guard let record = records[match.ownerID] else { return nil }
                if let floor, match.similarity < floor { lists.markWeak(.audio(record)) }
                lists.describe(.audio(record)) {
                    let chunks = EmbeddingText.chunks(
                        of: record,
                        maxCharacters: engine.maxCharacters
                    )
                    return Self.snippet(chunks, match.chunk)
                }
                return (match.similarity, .audio(record))
            }
        }
        guard !lists.hasKeywordMatches else {
            lists.add(screens.map { ($0.source, "") }, foundBy: .meaning)
            lists.add(speech.map { ($0.source, "") }, foundBy: .meaning)
            return
        }
        if request.mode == .hybrid {
            let share = WordShare(request.query)
            screens = Self.rewarding(share, in: screens)
            speech = Self.rewarding(share, in: speech)
        }
        lists.add(Self.alternating(screens, speech).map { ($0.source, "") }, foundBy: .meaning)
    }

    private static func rewarding(_ share: WordShare, in matches: [Found]) -> [Found] {
        matches
            .map { match -> Found in
                (match.similarity + share.bonus(for: match.source), match.source)
            }
            .enumerated()
            .sorted { ($1.element.similarity, $0.offset) < ($0.element.similarity, $1.offset) }
            .map(\.element)
    }

    static func alternating(_ screens: [Found], _ speech: [Found]) -> [Found] {
        guard let screen = screens.first, let remark = speech.first else { return screens + speech }
        let speechLeads = remark.similarity > screen.similarity + speechLead
        let (closer, other) = speechLeads ? (speech, screens) : (screens, speech)
        return (0..<max(closer.count, other.count)).flatMap { index in
            [closer, other].compactMap { $0.indices.contains(index) ? $0[index] : nil }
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
