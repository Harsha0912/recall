import Foundation
import RecallCore
import RecallKit
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallServer

@Test func transcriptContinuationReturnsEachMatchingLineOnce() async throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    var expected: [String] = []
    for index in 0..<24 {
        let time = start.addingTimeInterval(Double(index) / 4)
        let speaker = index % 4 == 1 ? "Other" : "Jamie"
        let text = "Line \(index) " + String(repeating: "word ", count: 220)
        if speaker == "Jamie" { expected.append(text) }
        try database.transcripts.insert(
            TranscriptRecord(
                stream: .mic,
                startedAt: time,
                endedAt: time.addingTimeInterval(1),
                speaker: speaker,
                text: text
            )
        )
    }
    let queries = RecallQueries(
        database: database,
        searcher: ServiceSearch(database: database, engine: nil),
        control: RecordingControl(dataDirectory: folder),
        dataDirectory: folder
    )
    let tools = MCPTools(queries: queries, dataFolder: folder.path)
    let until = start.addingTimeInterval(6).ISO8601Format()
    for limit in [1, 2_000] {
        var since = start.ISO8601Format()
        var received: [String] = []
        var reachedEnd = false
        for _ in expected.indices {
            let result = await tools.call(
                "get_transcript",
                arguments: [
                    "since": .string(since), "until": .string(until), "speaker": "Jamie",
                    "limit": .integer(limit),
                ]
            )
            guard case .array(let blocks) = result.objectValue?["content"] else {
                Issue.record("Missing transcript content")
                return
            }
            let text = try #require(blocks.first?.objectValue?["text"]?.stringValue)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let page = try decoder.decode(RecordPage.self, from: Data(text.utf8))
            if received.isEmpty {
                #expect(page.hasMore)
                #expect(page.entries.count < expected.count)
            }
            #expect(!page.entries.isEmpty)
            received += page.entries.map(\.text)
            if !page.hasMore {
                reachedEnd = true
                #expect(page.nextSince == nil)
                break
            }
            if limit == 2_000 { #expect(page.note == RecallQueries.transcriptPageNote) }
            let next = try #require(page.nextSince).ISO8601Format()
            #expect(next > since)
            since = next
        }
        #expect(reachedEnd)
        #expect(received == expected)
    }
}
