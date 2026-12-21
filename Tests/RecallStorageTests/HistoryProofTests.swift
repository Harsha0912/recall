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
