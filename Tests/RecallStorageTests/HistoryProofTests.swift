import Foundation
import RecallCore
import Testing

@testable import RecallStorage

struct HistoryProofTests {
    private func transcript(at date: Date) -> TranscriptRecord {
        TranscriptRecord(
            stream: .mic,
            startedAt: date,
            endedAt: date.addingTimeInterval(5),
            speaker: "speaker 1",
            text: "generated words"
        )
    }

    @Test func anEmptyLibraryHasNoHistory() throws {
        let database = try TempDatabase().openDatabase()
        #expect(try !database.holdsHistory(before: Date().addingTimeInterval(3_600)))
    }

    @Test(arguments: [
        "oldScreen", "oldTranscript", "edgeOfTheHour", "justBefore", "hiddenApp",
    ])
    func historyBeforeTheCutoffCountsWhateverItsAge(scenario name: String) throws {
        let database = try TempDatabase().openDatabase()
        let cutoff = Date()
        switch name {
        case "oldScreen":
            try database.moments.insert(
                makeMoment("generated old screen", at: cutoff.timeIntervalSince1970 - 7_200)
            )
        case "oldTranscript":
            _ = try database.transcripts.insert(transcript(at: cutoff.addingTimeInterval(-7_200)))
        case "edgeOfTheHour":
            _ = try database.transcripts.insert(transcript(at: cutoff.addingTimeInterval(-3_595)))
        case "justBefore":
            try database.moments.insert(
                makeMoment("generated recent screen", at: cutoff.timeIntervalSince1970 - 1)
            )
        default:
            try database.moments.insert(
                makeMoment(
                    "generated hidden screen",
                    app: "Vault",
                    bundleID: "com.example.Vault",
                    at: cutoff.timeIntervalSince1970 - 30
                )
            )
        }
        #expect(try database.holdsHistory(before: cutoff))
        #expect(try database.holdsHistory(before: cutoff.addingTimeInterval(10)))
        #expect(try database.holdsHistory(before: cutoff.addingTimeInterval(7_200)))
        let shared = database.hiding(ShareFilter(bundleIDs: ["com.example.Vault"], hosts: []))
        #expect(try shared.holdsHistory(before: cutoff))
    }

    @Test(arguments: ["screen", "transcript", "audio", "video", "pin"])
    func aLibraryRemembersThatItOnceSavedSomething(kind: String) throws {
        let temp = try TempDatabase()
        let database = try temp.openDatabase()
        #expect(try !database.hasEverSaved())
        let now = Date()
        switch kind {
        case "screen":
            try database.moments.insert(
                makeMoment("generated screen", at: now.timeIntervalSince1970)
            )
        case "transcript":
            _ = try database.transcripts.insert(transcript(at: now))
        case "video":
            _ = try database.video.insertSegment(
                VideoSegment(
                    displayID: 1,
                    file: "generated.mov.enc",
                    startedAt: now,
                    endedAt: now.addingTimeInterval(5),
                    bytes: 10,
                    width: 10,
                    height: 10
                )
            )
        case "pin":
            _ = try database.pins.insert(Pin(time: now, app: "Notes", title: "Generated"))
        default:
            _ = try database.audioSegments.insert(
                AudioSegment(
                    stream: .mic,
                    file: "generated.m4a",
                    startedAt: now,
                    endedAt: now.addingTimeInterval(5),
                    bytes: 10
                )
            )
        }
        #expect(try database.hasEverSaved())
        guard ["screen", "transcript"].contains(kind) else { return }
        _ = try database.deleteRecords(from: .distantPast, to: .distantFuture)
        #expect(try database.moments.count() == 0)
        #expect(try database.transcripts.count() == 0)
        #expect(try temp.openDatabase().hasEverSaved())
    }

    @Test func aLibraryWhoseTextAllAgedOutOnceSavedSomething() throws {
        let temp = try TempDatabase()
        let database = try temp.openDatabase()
        let old = Date().addingTimeInterval(-100 * 86_400)
        try database.moments.insert(makeMoment("generated old", at: old.timeIntervalSince1970))
        _ = try database.deleteTextWithCopies(before: Date(), copiesBefore: Date())
        #expect(try database.moments.count() == 0)
        #expect(try temp.openDatabase().hasEverSaved())
    }

    @Test func aFreshLibraryThatRecordsAfterTheCutoffDoesNotCount() throws {
        let database = try TempDatabase().openDatabase()
        let cutoff = Date()
        try database.moments.insert(
            makeMoment("generated new screen", at: cutoff.timeIntervalSince1970 + 1)
        )
        _ = try database.transcripts.insert(transcript(at: cutoff))
        #expect(try !database.holdsHistory(before: cutoff))
        #expect(try database.holdsHistory(before: cutoff.addingTimeInterval(2)))
    }

    @Test func theProofStaysTheSameAcrossAReopen() throws {
        let temp = try TempDatabase()
        let first = try temp.openDatabase()
        let cutoff = Date()
        _ = try first.transcripts.insert(transcript(at: cutoff.addingTimeInterval(-3_595)))
        let schema = try first.schemaVersion()
        #expect(try first.holdsHistory(before: cutoff))

        let reopened = try temp.openDatabase()
        try reopened.moments.insert(
            makeMoment("generated screen after reopening", at: cutoff.timeIntervalSince1970 + 5)
        )
        #expect(try reopened.schemaVersion() == schema)
        #expect(try reopened.holdsHistory(before: cutoff))
        #expect(try reopened.holdsHistory(before: cutoff.addingTimeInterval(10)))
    }
}
