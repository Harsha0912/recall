import Foundation
import Testing

@testable import RecallStorage

@Test func tableLinesCountRowsAndBytesWithoutShowingText() throws {
    let temp = try TempDatabase()
    let database = try temp.openDatabase()
    let now = Date().timeIntervalSince1970
    try database.moments.insert(makeMoment("a secret line nobody should see", at: now))

    let lines = try database.tableLines()

    #expect(lines.contains("moments, updated  1  0"))
    #expect(lines.contains("moment blocks  1"))
    #expect(lines.contains("last 24 hours Notes  1"))
    #expect(lines.contains { $0.hasPrefix("bytes moments_fts_data  ") })
    #expect(!lines.contains { $0.contains("secret") })
}
