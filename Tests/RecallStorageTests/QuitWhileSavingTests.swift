import Foundation
import RecallCore
import RecallProcessTestSupport
import Testing

@testable import RecallStorage

extension ProcessRaceTests {
    @Test func quittingWhileTheDatabaseIsInUseEndsBeforeTheLibraryShutsDown() async throws {
        let root = try makeTemporaryFolder("quit-while-saving")
        defer { try? FileManager.default.removeItem(at: root) }
        let data = root.appendingPathComponent("data")
        let keys = try makeKeysFolder(in: root)
        let go = root.appendingPathComponent("go")
        try Data().write(to: go)
        let helper = try #require(ProcessRace.helperURL)
        var rows = 0

        for _ in 0..<8 {
            let result = try await runProcess(
                helper,
                ["quit-while-saving", data.path, keys.path, go.path]
            )
            #expect(result.status == 0)
            #expect(result.output == "")

            let key = try Data(contentsOf: keys.appendingPathComponent(KeyName.database.rawValue))
            let database = try RecallDatabase(
                databaseURL: data.appendingPathComponent(RecallDatabase.fileName),
                keyStore: InMemoryKeyStore(key: key)
            )
            let saved = try database.moments.count()
            #expect(saved >= rows + 6)
            rows = saved
            let sound = try database.database.prepare("PRAGMA integrity_check")
            #expect(try sound.step())
            #expect(sound.string(at: 0) == "ok")
            let damaged = try database.database.prepare("PRAGMA cipher_integrity_check")
            #expect(try !damaged.step())
        }
    }
}
