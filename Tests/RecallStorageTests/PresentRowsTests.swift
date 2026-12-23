import Foundation
import RecallCore
import Testing

@testable import RecallStorage

private let start = Date(timeIntervalSince1970: 1_800_000_000)

private func screen(_ bundleID: String, url: String? = nil) -> Moment {
    Moment(
        timestamp: start,
        appName: "Fixture",
        bundleID: bundleID,
        windowTitle: "Page",
        url: url,
        text: "ledger",
        source: .accessibility
    )
}

@Test func presentRowsFollowDeletionsRulesAndReusedIDs() throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-present-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    var open = screen("com.example.notes", url: "https://garden.example/a")
    let vault = screen("com.example.vault")
    for moment in [open, vault] { try database.moments.insert(moment) }
    let speech = try database.transcripts.insert(
        TranscriptRecord(
            stream: .mic,
            startedAt: start,
            endedAt: start.addingTimeInterval(5),
            speaker: "Me",
            text: "It's a \"plan\""
        )
    )
    let id = try #require(speech.id)
    func present(_ database: RecallDatabase) throws -> PresentRows {
        try database.present(moments: [open.id, vault.id, UUID()], transcripts: [id, id + 9])
    }

    let all = try present(database)
    #expect(all.moments == [open.id, vault.id])
    #expect(all.has(speech))
    let shared = database.hiding(
        ShareFilter(bundleIDs: ["com.example.vault"], hosts: ["bank.example"])
    )
    #expect(try present(shared).moments == [open.id])

    open.url = "https://bank.example/a"
    try database.moments.update(open)
    #expect(try present(database).has(open.id))
    #expect(try present(shared).moments.isEmpty)

    var renamed = speech
    renamed.speaker = "Speaker 2"
    try database.transcripts.updateSpeakers(of: [renamed])
    #expect(try present(database).has(speech))
    #expect(
        try !present(database).has(
            TranscriptRecord(
                stream: .mic,
                startedAt: start,
                endedAt: start.addingTimeInterval(5),
                text: speech.text
            )
        )
    )

    try database.transcripts.delete(from: speech.startedAt, to: speech.endedAt)
    #expect(try !present(database).has(speech))
    var other = speech
    other.text = "Another plan"
    try #require(try database.transcripts.insert(other).id == id)
    #expect(try !present(database).has(speech))
    try database.moments.delete(from: start, to: start.addingTimeInterval(1))
    #expect(try present(database).moments.isEmpty)
}

@Test func aPageEmptiedSinceItWasReadIsNotPresent() throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-present-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let read = screen("com.example.notes")
    try database.moments.insert(read)
    #expect(try database.present(moments: [read.id], transcripts: []).has(read))

    var emptied = read
    emptied.windowTitle = ""
    emptied.text = ""
    try database.moments.update(emptied)

    let present = try database.present(moments: [read.id], transcripts: [])
    #expect(!present.has(read))
    #expect(!present.has(read.id))
    #expect(present.has(read.id, wasEmptied: true))
    #expect(present.has(emptied))
}
