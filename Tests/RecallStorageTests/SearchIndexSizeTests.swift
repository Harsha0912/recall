import Foundation
import RecallCore
import Testing

@testable import RecallStorage

@Test func aMomentUpdatedManyTimesKeepsItsSearchIndexSmall() throws {
    let temp = try TempDatabase()
    let database = try temp.openDatabase()
    var lines = (0..<40).map { "line \($0) alpha\($0) bravo\($0 * 7) charlie\($0 * 13)" }
    var moment = makeMoment(lines.joined(separator: "\n"), at: 1_800_000_000)
    try database.moments.insert(moment)
    for step in 0..<60 {
        lines.append("reply \(step) delta\(step) echo\(step * 3) foxtrot\(step * 11)")
        moment.text = lines.joined(separator: "\n")
        moment.updatedAt = Date(timeIntervalSince1970: 1_800_000_000 + Double(step))
        try database.moments.update(moment)
    }

    let indexBytes = try scalar(
        database.moments,
        "SELECT sum(length(block)) FROM moments_fts_data"
    )

    #expect(indexBytes < Int64(moment.text.utf8.count * 3), "\(indexBytes) bytes")
    #expect(try database.moments.search("foxtrot649").count == 1)
    #expect(try database.moments.search("echo0").count == 1)
}

@Test func secureDeleteIsTurnedOnForBothSearchIndexes() throws {
    let temp = try TempDatabase()
    _ = try temp.openDatabase()
    let database = try temp.openDatabase()

    for index in Schema.searchIndexes {
        let sql = "SELECT v FROM \(index)_config WHERE k = 'secure-delete'"
        #expect(try scalar(database.moments, sql) == 1)
    }
}

private func scalar(_ store: MomentStore, _ sql: String) throws -> Int64 {
    let statement = try store.database.prepare(sql)
    return try statement.step() ? statement.int64(at: 0) : 0
}
