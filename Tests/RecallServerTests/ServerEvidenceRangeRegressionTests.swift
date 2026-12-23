import Foundation
import RecallKit
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallServer

@Test func anEvidenceRangeThatStartsNowIsCheckedInsteadOfCalledFuture() throws {
    let folder = temporaryFolder("recall-evidence-now")
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let queries = RecallQueries(
        database: database,
        searcher: KeywordSearch(database: database),
        control: RecordingControl(dataDirectory: folder),
        dataDirectory: folder
    )
    let now = Date(timeIntervalSince1970: 1_764_324_000)
    let parameters = QueryParameters(["since": now.ISO8601Format()], now: now)

    let text = try MCPSearchEvidence.answer(
        SearchReply(mode: .keyword, results: []),
        parameters: parameters,
        queries: queries
    )

    #expect(text.hasPrefix("No match. No permitted"))
}
