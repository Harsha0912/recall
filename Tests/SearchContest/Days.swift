import Foundation
import RecallCore
import RecallEmbeddings

@testable import RecallKit
@testable import RecallServer
@testable import RecallStorage

final class DayTimes {
    var screens: [Int64: Double] = [:]
    var speech: [Int64: Double] = [:]

    init(_ database: RecallDatabase) throws {
        let shown = try database.database.prepare("SELECT rowid, timestamp FROM moments")
        while try shown.step() { screens[shown.int64(at: 0)] = shown.date(at: 1).timeIntervalSince1970 }
        let said = try database.database.prepare("SELECT id, started_at FROM transcript_segments")
        while try said.step() { speech[said.int64(at: 0)] = said.date(at: 1).timeIntervalSince1970 }
    }
}

func pageNumber(_ text: String) -> Double {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
    return Double(hash % 1_000_000_007)
}

func row(_ item: SearchItem, _ list: Double, _ score: Double) -> [Double] {
    let page =
        switch item.source {
        case .screen(let moment): pageNumber(moment.appName + "\n" + moment.windowTitle)
        case .audio: 0.0
        }
    return spot(item) + [list, score, page, item.foundBy.contains(.keyword) ? 1 : 0]
}

extension Doors {
    func shown(_ question: String, _ limit: Int, since: Date? = nil, until: Date? = nil) async throws -> [SearchItem] {
        var request = SearchRequest(query: question, since: since, until: until, limit: limit)
        setClock(&request, now)
        request.groupsRepeatedSpeech = true
        return try await search.localSearch(request).items
    }

    func days(_ question: AskedQuestion, database: RecallDatabase, engine: any EmbeddingEngine, times: DayTimes) async throws -> [[Double]] {
        let day = 86_400.0
        let start = (question.from / day).rounded(.down) * day
        var rows = try await shown(question.q, 100).map { row($0, 0, $0.score) }
        rows += try await shown(
            question.q, 50, since: Date(timeIntervalSince1970: start), until: Date(timeIntervalSince1970: start + day)
        ).map { row($0, 1, $0.score) }
        guard let query = try await engine.embed([question.q], as: .query).first else { return rows }
        let meaning = MeaningSearch(store: database.embeddings, model: engine.modelID)
        let share = WordShare(question.q)
        func best(_ found: [MeaningSearch.Match], _ at: [Int64: Double]) -> [MeaningSearch.Match] {
            var count: [Double: Int] = [:]
            return found.filter { match in
                guard let time = at[match.ownerID] else { return false }
                count[(time / day).rounded(.down), default: 0] += 1
                return count[(time / day).rounded(.down)]! <= 12
            }
        }
        let everything = 10_000_000
        let seen = best(try meaning.nearestMoments(to: query, filter: VectorFilter(), limit: everything), times.screens)
        let moments = try database.moments.moments(rowIDs: seen.map(\.ownerID))
        for match in seen {
            guard let moment = moments[match.ownerID] else { continue }
            let item = SearchItem(source: .screen(moment), snippet: "", score: 0, foundBy: [.meaning])
            rows.append(row(item, 2, Double(match.similarity + share.bonus(for: item.source))))
        }
        let heard = best(try meaning.nearestTranscripts(to: query, filter: VectorFilter(), limit: everything), times.speech)
        let lines = try database.transcripts.segments(ids: heard.map(\.ownerID))
        for match in heard {
            guard let line = lines[match.ownerID] else { continue }
            let item = SearchItem(source: .audio(line), snippet: "", score: 0, foundBy: [.meaning])
            rows.append(row(item, 2, Double(match.similarity + share.bonus(for: item.source))))
        }
        return rows
    }
}
