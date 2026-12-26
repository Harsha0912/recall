import Foundation
import Testing

@testable import RecallStorage

@Test func theDatabaseWaitsFullTimeAgainAfterAShortRetry() throws {
    let temp = try TempDatabase()
    defer { try? FileManager.default.removeItem(at: temp.url.deletingLastPathComponent()) }
    let database = try temp.openDatabase()
    try database.database.execute("DROP TABLE free_pages_scrubbed")
    let reader = try temp.openDatabase()
    try database.moments.insert(makeMoment("made up words"))
    try reader.database.execute("BEGIN")
    #expect(try reader.moments.count() == 1)
    func busyTimeout() throws -> Int? {
        let statement = try database.database.prepare("PRAGMA busy_timeout")
        return try statement.step() ? statement.int(at: 0) : nil
    }
    let usual = Int(Database.busyTimeoutMilliseconds)
    #expect(try busyTimeout() == usual)

    #expect(try database.scrubFreePagesOnceIfDue(rewritten: true) == .waitingForReaders)
    #expect(try busyTimeout() == usual)

    try reader.database.execute("COMMIT")
    #expect(try database.scrubFreePagesOnceIfDue(rewritten: true) == .done)
    #expect(try busyTimeout() == usual)
}
