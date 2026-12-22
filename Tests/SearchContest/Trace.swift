import Foundation
import RecallCore
import RecallEmbeddings

@testable import RecallKit
@testable import RecallStorage

func rows(_ sql: String, _ database: RecallDatabase, _ question: AskedQuestion) throws -> Set<Int64> {
    let statement = try database.database.prepare(sql)
    try statement.bind(question.from - 1, at: 1)
    try statement.bind(question.to + 1, at: 2)
    var found: Set<Int64> = []
    while try statement.step() { found.insert(statement.int64(at: 0)) }
    return found
}

func traced(
    _ question: AskedQuestion,
    database: RecallDatabase,
    engine: any EmbeddingEngine
) async throws -> [[Double]] {
    guard let query = try await engine.embed([question.q], as: .query).first else { return [] }
    let search = MeaningSearch(store: database.embeddings, model: engine.modelID)
    let everything = 10_000_000
    let screens = try search.nearestMoments(to: query, filter: VectorFilter(), limit: everything)
    let speech = try search.nearestTranscripts(to: query, filter: VectorFilter(), limit: everything)
    let shown = try rows(
        "SELECT rowid FROM moments WHERE timestamp BETWEEN ? AND ?", database, question
    )
    let said = try rows(
        "SELECT id FROM transcript_segments WHERE started_at BETWEEN ? AND ?", database, question
    )
    return [placed(screens, shown), placed(speech, said)]
}

func placed(_ matches: [MeaningSearch.Match], _ wanted: Set<Int64>) -> [Double] {
    var result: [Double] = [0, 0, 0]
    if let best = matches.first { result[2] = Double(best.similarity) }
    if let place = matches.firstIndex(where: { wanted.contains($0.ownerID) }) {
        result[0] = Double(place + 1)
        result[1] = Double(matches[place].similarity)
    }
    return result
}
