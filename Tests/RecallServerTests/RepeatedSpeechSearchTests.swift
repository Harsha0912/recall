import Foundation
import RecallCore
import RecallEmbeddings
import RecallKit
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallServer

private let start = Date(timeIntervalSince1970: 1_800_000_000)

private struct SpeechHistory {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-repeated-speech-\(UUID().uuidString)")
    let database: RecallDatabase

    init() throws {
        database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    }

    func clean() {
        try? FileManager.default.removeItem(at: folder)
    }

    func say(
        _ text: String,
        at offset: TimeInterval,
        for length: TimeInterval = 4,
        stream: AudioStream = .system,
        speaker: String? = nil
    ) throws {
        try database.transcripts.insert(
            TranscriptRecord(
                stream: stream,
                startedAt: start + offset,
                endedAt: start + offset + length,
                speaker: speaker,
                text: text
            )
        )
    }

    func queries(meaning: Bool = false) async throws -> RecallQueries {
        let engine = meaning ? HashingEmbeddingEngine() : nil
        if let engine {
            _ = try await EmbeddingIndexer(database: database, engine: engine, battery: .never)
                .indexAll(now: { start + 100_000_000 })
        }
        return RecallQueries(
            database: database,
            searcher: ServiceSearch(database: database, engine: engine),
            control: RecordingControl(dataDirectory: folder),
            dataDirectory: folder
        )
    }

    func search(
        _ query: String,
        meaning: Bool = false,
        _ extra: [String: JSONValue] = [:]
    ) async throws -> SearchReply {
        try await Self.search(try await queries(meaning: meaning), query, extra)
    }

    static func search(
        _ queries: RecallQueries,
        _ query: String,
        _ extra: [String: JSONValue] = [:]
    ) async throws -> SearchReply {
        var arguments = extra
        arguments["q"] = .string(query)
        if arguments["limit"] == nil { arguments["limit"] = .integer(5) }
        let tools = MCPTools(queries: queries, dataFolder: queries.dataDirectory.path)
        let result = await tools.call("search", arguments: arguments)
        guard case .array(let blocks) = result.objectValue?["content"] else {
            throw APIError.badRequest("Missing content")
        }
        let text = try #require(blocks.first?.objectValue?["text"]?.stringValue)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(SearchReply.self, from: Data(text.utf8))
    }
}

private let topics = [
    "cobalt", "saffron", "juniper", "granite", "meadow", "lantern", "walnut", "harbor",
    "velvet", "copper", "maple", "orchid", "pebble", "quartz", "russet", "tundra",
    "violet", "willow", "zephyr", "amber", "birch", "cedar", "dahlia", "ember",
]

private func topicResults(meaning: Bool, savedTwice: Bool) async throws -> [[SearchResult]] {
    let history = try SpeechHistory()
    defer { history.clean() }
    for (index, topic) in topics.enumerated() {
        let base = Double(index) * 86_400
        let echoed = "The \(topic) delivery is Monday."
        try history.say(echoed, at: base)
        if savedTwice {
            try history.say(echoed.lowercased(), at: base + 0.2, stream: .mic, speaker: "Speaker 1")
        }
        try history.say("Is the \(topic) delivery insured?", at: base + 3_600)
        try history.say("Ask Priya about \(topic) delivery.", at: base + 7_200)
        try history.say("Nobody signed the \(topic) delivery.", at: base + 10_800)
        try history.say(
            "After a long talk about vans, the \(topic) crew agreed that the delivery moves to "
                + "Thursday because the bridge on the north road stays closed until Wednesday.",
            at: base + 14_400,
            for: 12
        )
    }
    let queries = try await history.queries(meaning: meaning)
    var answers: [[SearchResult]] = []
    for topic in topics {
        let reply = try await SpeechHistory.search(queries, "\(topic) delivery")
        #expect(reply.mode == (meaning ? .hybrid : .keyword))
        answers.append(reply.results)
    }
    #expect(try history.database.transcripts.count() == topics.count * (savedTwice ? 6 : 5))
    return answers
}

private func topicsWithTheirAnswer(_ answers: [[SearchResult]]) -> Int {
    answers.enumerated().filter { index, results in
        results.contains { $0.startedAt == start + Double(index) * 86_400 + 14_400 }
    }.count
}

@Test(arguments: [false, true])
func speechSavedTwiceSearchesLikeSpeechSavedOnce(meaning: Bool) async throws {
    let once = try await topicResults(meaning: meaning, savedTwice: false)
    let twice = try await topicResults(meaning: meaning, savedTwice: true)
    let found = (topicsWithTheirAnswer(once), topicsWithTheirAnswer(twice))
    print("REPEATED_SPEECH hybrid=\(meaning) once=\(found.0)/24 twice=\(found.1)/24")

    #expect(once.allSatisfy { $0.count == 5 })
    #expect(found.0 > 0)
    #expect(twice == once)
}

@Test(arguments: [false, true], [-0.4, 0, 0.4])
func theSystemAudioRowStandsForItsEcho(meaning: Bool, echo: TimeInterval) async throws {
    let history = try SpeechHistory()
    defer { history.clean() }
    let text = "I will send the cobalt contract on Monday."
    try history.say(text, at: 10, stream: .system, speaker: "Speaker 2")
    try history.say(text, at: 10 + echo, stream: .mic, speaker: "Me")
    try history.say(text, at: 100, stream: .mic, speaker: "Me")

    let results = try await history.search("cobalt contract", meaning: meaning).results
    let first = try #require(results.first { $0.startedAt < start + 60 })

    #expect(results.count == 2)
    #expect(first.stream == "system")
    #expect(first.speaker == "Speaker 2")
    #expect(first.startedAt == start + 10)
    #expect(first.snippet.contains("contract"))
}

@Test(arguments: [(0.9, 0.8, 2), (1.5, 4, 2), (0.9, 4, 1)])
func sameWordsNeedACloseStartAndAnOverlap(
    gap: TimeInterval,
    length: TimeInterval,
    expected: Int
) async throws {
    let history = try SpeechHistory()
    defer { history.clean() }
    let text = "Yes the cobalt one."
    try history.say(text, at: 0, for: length, stream: .system)
    try history.say(text, at: gap, for: length, stream: .mic)

    #expect(try await history.search("cobalt").results.count == expected)
}

@Test(arguments: [4.0, 35, 300, 86_400])
func theSameWordsSaidAgainLaterStayTwoResults(gap: TimeInterval) async throws {
    let history = try SpeechHistory()
    defer { history.clean() }
    let text = "Please lock the cobalt cabinet tonight."
    try history.say(text, at: 0, speaker: "Speaker 1")
    try history.say(text, at: gap, speaker: "Speaker 1")

    let times = try await history.search("cobalt cabinet").results.map(\.startedAt)

    #expect(Set(times) == [start, start + gap])
}

@Test func aSentenceReadBackAsTheFirstOneEndsStaysTwoResults() async throws {
    let history = try SpeechHistory()
    defer { history.clean() }
    try history.say("The cobalt code is nine four two.", at: 0, stream: .system)
    try history.say("The cobalt code is nine four two.", at: 3, stream: .mic)

    #expect(try await history.search("cobalt code").results.count == 2)
}

@Test func shortOrDifferentWordsAtTheSameTimeStayTwoResults() async throws {
    let history = try SpeechHistory()
    defer { history.clean() }
    try history.say("Cobalt sounds good.", at: 0, stream: .system)
    try history.say("Cobalt sounds good.", at: 0, stream: .mic)
    try history.say("The saffron order is forty boxes.", at: 60, stream: .system)
    try history.say("The saffron order is fourteen boxes.", at: 60, stream: .mic)

    #expect(try await history.search("cobalt").results.count == 2)
    #expect(try await history.search("saffron order").results.count == 2)
}

@Test func filtersStillReachEachCopyOfTheSameSpeech() async throws {
    let history = try SpeechHistory()
    defer { history.clean() }
    let text = "The cobalt delivery moves to Monday."
    try history.say(text, at: 0, stream: .system, speaker: "Speaker 2")
    try history.say(text, at: 1, stream: .mic, speaker: "Speaker 1")

    for speaker in ["Speaker 1", "Speaker 2"] {
        let reply = try await history.search("cobalt", ["speaker": .string(speaker)])
        #expect(reply.results.map(\.speaker) == [speaker])
    }
    let since = ISO8601DateFormatter().string(from: start + 1)
    let late = try await history.search("cobalt", ["since": .string(since)])
    #expect(late.results.contains { $0.stream == "mic" })
    #expect(try await history.search("cobalt", ["app": .string("Notes")]).results.isEmpty)
}

@Test func onlyMCPSearchGroupsSpeechSavedTwice() async throws {
    let history = try SpeechHistory()
    defer { history.clean() }
    let text = "The cobalt delivery moves to Monday."
    try history.say(text, at: 0, stream: .system)
    try history.say(text, at: 0.2, stream: .mic)
    let queries = try await history.queries()

    #expect(try await SpeechHistory.search(queries, "cobalt").results.count == 1)
    #expect(try await queries.search(QueryParameters(["q": "cobalt"])).results.count == 2)
    let transcript = try history.database.transcripts.segments(from: start, to: start + 10)
    #expect(transcript.map(\.text) == [text, text])
}
