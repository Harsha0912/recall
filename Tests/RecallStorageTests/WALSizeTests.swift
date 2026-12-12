import Foundation
import RecallCore
import Testing

@testable import RecallStorage

@Test func theWriteAheadLogStaysNearItsLimit() throws {
    let folder = try makeTemporaryFolder("wal-size")
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())

    for index in 0..<800 {
        let text = "moment \(index) " + String(repeating: "lorem ipsum dolor sit amet ", count: 200)
        try database.moments.insert(makeMoment(text, at: 1_800_000_000 + Double(index)))
    }

    let wal = folder.appendingPathComponent(RecallDatabase.fileName + "-wal")
    let size = try FileManager.default.attributesOfItem(atPath: wal.path)[.size] as? Int ?? 0
    #expect(size > 0)
    #expect(size < 2 * RecallDatabase.walSizeLimitBytes)
}
