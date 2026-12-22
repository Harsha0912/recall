import Foundation
import RecallCore
import RecallKit
import Testing

@testable import RecallServer
@testable import RecallStorage

private let instant = Date(timeIntervalSince1970: 1_800_000_000)

private struct Walkthrough: Sendable {
    let db: RecallDatabase
    let queries: RecallQueries

    init(in folder: URL) throws {
        let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
        db = database
        queries = RecallQueries(
            database: database,
            searcher: ServiceSearch(database: database, engine: nil),
            control: RecordingControl(dataDirectory: folder),
            dataDirectory: folder
        )
    }

    func add(_ source: AudioStream, _ text: String, _ offset: Double, speaker: String? = "Tester")
        throws
    {
        let start = instant.addingTimeInterval(offset)
        try db.transcripts.insert(
            TranscriptRecord(
                stream: source,
                startedAt: start,
                endedAt: start.addingTimeInterval(0.25),
                speaker: speaker,
                text: text
            )
        )
    }

    func request(
        _ server: MCPServer,
        _ args: [String: Any],
        tool: String = "get_transcript",
        error: Bool = false
    ) async throws -> String {
        let message: [String: Any] = [
            "jsonrpc": "2.0", "id": 1, "method": "tools/call",
            "params": ["name": tool, "arguments": args] as [String: Any],
        ]
        let bytes = try JSONSerialization.data(withJSONObject: message)
        let reply = await server.handle(bytes)
        let data = try #require(reply)
        let wire = try JSONSerialization.jsonObject(with: data)
        let json = try #require(wire as? [String: Any])
        let result = try #require(json["result"] as? [String: Any])
        #expect((result["isError"] as? Bool ?? false) == error)
        let content = try #require(result["content"] as? [[String: Any]])
        return try #require(content.first?["text"] as? String)
    }
}

@Test func microphoneSourceAndStoredSpeakerFiltersStayDistinctInMCP() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let sample = try Walkthrough(in: folder)
    let server = MCPServer(queries: sample.queries)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    func entries(_ filters: [String: Any]) async throws -> [RecordEntry] {
        var args = filters
        args["since"] = (instant - 120).ISO8601Format()
        args["until"] = instant.ISO8601Format()
        let json = try await sample.request(server, args)
        return try decoder.decode(RecordPage.self, from: Data(json.utf8)).entries
    }
    func hits(_ speaker: String) async throws -> [SearchResult] {
        let args: [String: Any] = [
            "q": "orchard", "kind": "audio", "speaker": speaker, "limit": 10,
        ]
        let json = try await sample.request(server, args, tool: "search")
        return try decoder.decode(SearchReply.self, from: Data(json.utf8)).results
    }
    try sample.add(.mic, "Orchard visit", -30, speaker: "Speaker 1")
    try sample.add(.mic, "Orchard harvest", -20, speaker: nil)
    try sample.add(.system, "Orchard delivery", -10, speaker: "Speaker 1")
    #expect(try await entries(["speaker": "Me"]).isEmpty)
    #expect(try await hits("Me").isEmpty)
    let numbered = try await entries(["speaker": "speaker 1"])
    #expect(numbered.map(\.stream) == ["mic", "system"])
    #expect(try await hits("Speaker 1").count == 2)

    try sample.add(.mic, "Orchard map", -50, speaker: "Me")
    try sample.add(.mic, "Orchard owner", -40, speaker: "Guest")
    let mic = try await entries(["micOnly": true])
    #expect(mic.map(\.speaker) == ["Me", "Guest", "Speaker 1", nil])
    #expect(mic.allSatisfy { $0.stream == "mic" })
    let legacy = try await entries(["speaker": "me"])
    #expect(legacy.map(\.text) == ["Orchard map"])
    let found = try await hits("mE")
    #expect(found.map(\.speaker) == ["Me"])
    #expect(found.map(\.startedAt) == legacy.map(\.startedAt))
    let filtered = try await entries(["micOnly": true, "speaker": "Speaker 1"])
    #expect(filtered.map(\.text) == ["Orchard visit"])
}

@Test func microphoneCheckReadsOnlyNewSpeechEvenAfterALateSave() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let sample = try Walkthrough(in: folder)
    let server = MCPServer(queries: sample.queries)
    let args: [String: Any] = ["micOnly": true, "until": instant.ISO8601Format()]
    try sample.add(.mic, "Previous pass", -121)
    try sample.add(.system, "A video about the same product", -20)
    try sample.add(.mic, "", -14)
    try sample.add(.mic, "Outside interval", 0)
    try sample.db.moments.insert(
        Moment(
            timestamp: instant.addingTimeInterval(-10),
            appName: "Editor",
            bundleID: "com.example.editor",
            windowTitle: "Private window title",
            text: "Unrelated screen text",
            source: .accessibility
        )
    )
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let before = try await sample.request(server, args)
    let empty = try decoder.decode(RecordPage.self, from: Data(before.utf8))
    #expect(empty.entries.isEmpty)
    #expect(!empty.hasMore)
    #expect(empty.note?.contains("Recording status is unknown") == true)

    try sample.add(.mic, "The finish resets the quantity. Test card 4111 1111 1111 1111", -10)
    let after = try await sample.request(server, args)
    let page = try decoder.decode(RecordPage.self, from: Data(after.utf8))
    #expect(page.entries.count == 1)
    let entry = try #require(page.entries.first)
    #expect(entry.stream == "mic")
    #expect(entry.startedAt == instant.addingTimeInterval(-10))
    #expect(entry.text.contains("finish resets the quantity"))
    #expect(entry.text.contains("[REDACTED:card]"))
    #expect(!after.contains("4111"))
    #expect(entry.app == nil)
    #expect(entry.windowTitle == nil)
    #expect(!after.contains("Unrelated screen text"))

    let base = ["until": instant.ISO8601Format()]
    let usual = try await sample.request(server, base)
    #expect(usual.contains("Previous pass"))
    #expect(usual.contains("A video about the same product"))
    #expect(usual.contains("Private window title"))
    let explicit = try await sample.request(
        server,
        ["micOnly": false, "until": instant.ISO8601Format()]
    )
    #expect(usual == explicit)
}

@Test func microphoneCheckFiltersBeforeThePageCutAndPreservesTies() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let sample = try Walkthrough(in: folder)
    for i in 1...80 {
        try sample.add(.system, "Playback \(i)", -Double(i))
    }
    try sample.add(.mic, "Other speaker", -100, speaker: "Other")
    try sample.add(.mic, "first", -120)
    try sample.add(.mic, "tied", -119.5)
    try sample.add(.mic, "last", -60)
    let args = ["speaker": "Tester", "limit": "1", "since": "2m"]
    let first = try sample.queries.transcript(QueryParameters(args, now: instant), micOnly: true)
    #expect(first.entries.map(\.text) == ["first", "tied"])
    #expect(first.hasMore)
    #expect(first.note?.contains("micOnly=true") == true)
    let cursor = try #require(first.nextSince)
    var next = args
    next["since"] = cursor.ISO8601Format()
    let last = try sample.queries.transcript(QueryParameters(next, now: instant), micOnly: true)
    #expect(last.entries.map(\.text) == ["last"])
    #expect(!last.hasMore)
    #expect(last.nextSince == nil)
}

@Test func microphoneCheckRejectsInvalidModesInsteadOfReturningMixedHistory() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let sample = try Walkthrough(in: folder)
    try sample.add(.system, "Should not fall back to all speech", -10)
    let server = MCPServer(queries: sample.queries)
    let bad: [[String: Any]] = [
        ["micOnly": 1], ["micOnly": "true"], ["micOnly": NSNull()],
        ["micOnly": true, "call": "2m"], ["micOnly": true, "conversations": 1],
    ]
    for request in bad {
        let text = try await sample.request(server, request, error: true)
        #expect(!text.contains("Should not fall back"))
        #expect(!text.contains("entries"))
    }
}

@Test func microphoneCheckGuidanceRequiresEvidenceAndNoAutomaticRecording() throws {
    let instructions = MCPServer.instructions(timeZone: .current)
    #expect(instructions.contains("You got that?"))
    #expect(instructions.contains("micOnly=true"))
    #expect(instructions.contains("skip get_current_context"))
    #expect(instructions.contains("Call only get_transcript"))
    #expect(instructions.contains("new matching remark"))
    #expect(instructions.contains("reuse the original until"))
    #expect(instructions.contains("Did that come through?"))
    #expect(instructions.contains("Empty means unverified"))
    #expect(instructions.contains("Never start recording"))
    let tool = try #require(
        MCPTools.definitions.first { $0.objectValue?["name"] == .string("get_transcript") }
    )
    let schema = try #require(tool.objectValue?["inputSchema"]?.objectValue)
    let mode = try #require(schema["properties"]?.objectValue?["micOnly"]?.objectValue)
    #expect(mode["type"] == .string("boolean"))
}

@Test(.timeLimit(.minutes(5)))
func microphoneCheckKeepsCommittedSpeechAcrossConcurrentReaders() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let sample = try Walkthrough(in: folder)
    let readers = (0..<8).map { _ in MCPServer(queries: sample.queries) }
    let writer = sample.db
    let rounds = 24
    var checks = 0
    for round in 0..<rounds {
        let offset = Double(3 * round)
        let start = instant.addingTimeInterval(offset)
        let finish = start.addingTimeInterval(2)
        try writer.inTransaction {
            try sample.add(.system, "Video playback", offset)
            try sample.add(.mic, "Order update \(round)", offset)
        }
        let responses = try await withThrowingTaskGroup(of: Int.self) { group in
            group.addTask {
                try sample.add(.mic, "Late update \(round)", offset + 1)
                return 0
            }
            for reader in readers {
                group.addTask {
                    let result = try await sample.request(
                        reader,
                        [
                            "since": start.ISO8601Format(), "until": finish.ISO8601Format(),
                            "micOnly": true,
                        ]
                    )
                    let decoder = JSONDecoder()
                    decoder.dateDecodingStrategy = .iso8601
                    let page = try decoder.decode(RecordPage.self, from: Data(result.utf8))
                    let values = page.entries.map(\.text)
                    #expect(
                        values == ["Order update \(round)"]
                            || values == ["Order update \(round)", "Late update \(round)"]
                    )
                    #expect(page.entries.allSatisfy { $0.stream == "mic" })
                    #expect(!page.hasMore)
                    return 1
                }
            }
            var count = 0
            for try await read in group { count += read }
            return count
        }
        checks += responses
        let saved = try await sample.request(
            readers[0],
            ["since": start.ISO8601Format(), "until": finish.ISO8601Format(), "micOnly": true]
        )
        #expect(saved.contains("Late update \(round)"))
        #expect(!saved.contains("Video playback"))
    }
    #expect(checks == readers.count * rounds)
    #expect(try writer.transcripts.count() == 3 * rounds)
}

@Test func theOriginalMicCheckStillFindsLateSpeechAfterTheTwoMinuteWindowMoves() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let sample = try Walkthrough(in: folder)
    let now = instant.addingTimeInterval(0.625)
    let later = now.addingTimeInterval(240)
    func read(_ parameters: [String: String], at time: Date) throws -> RecordPage {
        try sample.queries.transcript(QueryParameters(parameters, now: time), micOnly: true)
    }
    let empty = try read([:], at: now)
    #expect(empty.entries.isEmpty)
    let note = try #require(empty.note)
    let anchor = now.ISO8601Format(.init(includingFractionalSeconds: true))
    #expect(note.contains("until=\(anchor)"))
    #expect(note.contains("micOnly=true"))
    try sample.add(.mic, "too early", -119.38)
    try sample.add(.mic, "at start", -119.375)
    try sample.add(.mic, "last observation", 0.60)
    try sample.add(.mic, "next pass", 0.625)
    try sample.add(.mic, "unrelated", 233)
    try sample.add(.system, "video", -20)
    #expect(try read([:], at: later).entries.map(\.text) == ["unrelated"])
    let retry = try read(["until": anchor], at: later)
    #expect(retry.entries.map(\.text) == ["at start", "last observation"])
    let paged = try read(["limit": "1"], at: now)
    #expect(paged.hasMore)
    #expect(paged.note?.contains("since=nextSince") == true)
    #expect(paged.note?.contains("until=\(anchor)") == true)
    let since = instant.addingTimeInterval(-120).ISO8601Format()
    let custom = try read(["since": since, "limit": "1"], at: now)
    #expect(custom.hasMore)
    #expect(custom.note?.contains("until=\(anchor)") == true)
    let cursor = try #require(custom.nextSince)
    let more = try read(["since": cursor.ISO8601Format(), "until": anchor], at: later)
    #expect(more.entries.map(\.text) == ["last observation"])
}

@Test func aRelativeMicWindowOffersAFixedStartForALateRetry() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let sample = try Walkthrough(in: folder)
    let now = instant.addingTimeInterval(0.625)
    let first = try sample.queries.transcript(
        QueryParameters(["since": "1.5m"], now: now),
        micOnly: true
    )
    #expect(first.entries.isEmpty)
    let note = try #require(first.note)
    let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    let start = now.addingTimeInterval(-90).ISO8601Format(style)
    let end = now.ISO8601Format(style)
    #expect(note.contains("since=\(start), until=\(end)"))
    try sample.add(.mic, "outside request", -89.376)
    try sample.add(.mic, "the late remark", -89.375)
    try sample.add(.mic, "later test", 0.625)
    let retry = try sample.queries.transcript(
        QueryParameters(["since": start, "until": end], now: now.addingTimeInterval(240)),
        micOnly: true
    )
    #expect(retry.entries.map(\.text) == ["the late remark"])
}

@Test(arguments: [1, 2, 4, 123, 625, 700, 999])
func theMicRetryHintKeepsMillisecondBoundaries(milliseconds: Int) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let sample = try Walkthrough(in: folder)
    let now = instant.addingTimeInterval(Double(milliseconds) / 1_000)
    let page = try sample.queries.transcript(
        QueryParameters(["since": "1.5m"], now: now),
        micOnly: true
    )
    let note = try #require(page.note)
    let suffix = String(format: ".%03dZ", milliseconds)
    let start = instant.addingTimeInterval(-90).ISO8601Format().dropLast() + suffix
    let end = instant.ISO8601Format().dropLast() + suffix
    #expect(note.contains("since=\(start), until=\(end)"))
}
