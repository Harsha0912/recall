import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallApp

@MainActor
struct MeetingJourneyTests {
    @Test func aGeneratedMeetingProducesReviewedQuotesAndTracksAnExactMoment() async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let context = fixture.context
        let start = fixture.start
        let range = try #require(
            MeetingNotesRange(start: start, end: start.addingTimeInterval(40))
        )
        func insert(_ stream: AudioStream, _ seconds: Int, _ text: String) throws {
            try context.database.transcripts.insert(
                TranscriptRecord(
                    stream: stream,
                    startedAt: start.addingTimeInterval(Double(seconds)),
                    endedAt: start.addingTimeInterval(Double(seconds) + 2),
                    text: text
                )
            )
        }
        try insert(.mic, -1, "Earlier note")
        try insert(.mic, 4, "We decided to try seven labels.")
        try insert(.system, 4, "I will check the press proof.")
        try insert(.mic, 12, "password: fictional-passphrase")
        try insert(.mic, 20, "We agreed to discuss the hidden mockup.")
        try insert(.system, 39, "A later conversation")
        try fixture.screen(20, app: "Hidden")
        try context.database.moments.insert(
            Moment(
                timestamp: start.addingTimeInterval(3),
                appName: OwnApp.name,
                bundleID: OwnApp.bundleID,
                windowTitle: "Quick Search",
                text: "shown words",
                source: .accessibility,
                updatedAt: start.addingTimeInterval(14)
            )
        )
        try ConfigFile.setAppHide(
            "test.Hidden",
            duration: .always,
            dataDirectory: context.dataDirectory
        )
        let full = try await MeetingNotesPreview.load(
            context: context,
            range: range,
            micOnly: false
        )
        let local = try await MeetingNotesPreview.load(
            context: context,
            range: range,
            micOnly: true
        )
        let draft = MeetingHighlights.draft(lines: full.lines, partial: full.partial)
        #expect(draft.contains("We decided to try seven labels."))
        #expect(draft.contains("I will check the press proof."))
        #expect(local.lines.allSatisfy { $0.stream == "Microphone" })
        #expect(local.lines.count == 2)
        #expect(full.lines.count == 3)
        #expect(full.lines.contains { $0.quote.contains("[REDACTED:password]") })
        for text in ["Earlier note", "fictional-passphrase", "hidden mockup", "later conversation"]
        {
            #expect(!draft.contains(text))
            #expect(!full.lines.contains { $0.quote.contains(text) })
        }
        #expect(!local.lines.contains { $0.quote.contains("press proof") })
        try fixture.screen(4, app: "NewlyHidden")
        try ConfigFile.setAppHide(
            "test.NewlyHidden",
            duration: .always,
            dataDirectory: context.dataDirectory
        )
        let changed = try await MeetingNotesPreview.load(
            context: context,
            range: range,
            micOnly: false
        )
        #expect(!changed.lines.contains { $0.time == start.addingTimeInterval(4) })
        #expect(changed.lines.count == 1)
    }

    @Test func speechDuringAPageFromAHiddenSiteStaysOutAfterThePageWasDeleted() async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let context = fixture.context
        let start = fixture.start
        let range = try #require(
            MeetingNotesRange(start: start, end: start.addingTimeInterval(40))
        )
        for (second, text) in [(0.0, "Good morning"), (6, "The vault balance")] {
            try context.database.transcripts.insert(
                TranscriptRecord(
                    stream: .mic,
                    startedAt: start.addingTimeInterval(second),
                    endedAt: start.addingTimeInterval(second + 2),
                    text: text
                )
            )
        }
        try context.database.moments.insert(
            Moment(
                timestamp: start.addingTimeInterval(5),
                appName: "Safari",
                bundleID: "com.apple.Safari",
                windowTitle: "Vault",
                url: "https://vault.example/balance",
                text: "balance",
                source: .accessibility,
                updatedAt: start.addingTimeInterval(30)
            )
        )
        _ = try context.database.insertVideo(
            VideoSegment(
                displayID: 1,
                file: "media/video/day/vault.mp4.enc",
                startedAt: start.addingTimeInterval(5),
                endedAt: start.addingTimeInterval(9),
                bytes: 10,
                width: 64,
                height: 36
            ),
            frames: [
                PendingFrame(capturedAt: start.addingTimeInterval(8), offsetMilliseconds: 3_000)
            ]
        )
        try JSONSerialization.data(withJSONObject: ["claudeHiddenHosts": ["vault.example"]])
            .write(to: context.dataDirectory.appendingPathComponent("config.json"))
        func quotes() async throws -> [String] {
            try await MeetingNotesPreview.load(context: context, range: range, micOnly: false)
                .lines.map(\.quote)
        }
        #expect(try await quotes() == ["Good morning"])

        _ = try context.database.deleteRecords(
            from: start.addingTimeInterval(20),
            to: .distantFuture
        )

        #expect(try context.database.moments.count() == 1)
        #expect(try await quotes() == ["Good morning"])
    }

    @Test func clearingTheReviewInvalidatesWorkAlreadyInProgress() async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let range = try #require(
            MeetingNotesRange(start: fixture.start, end: fixture.start.addingTimeInterval(20))
        )
        try fixture.audio(2)
        let model = MeetingNotesModel(
            context: fixture.context,
            range: range,
            app: .webex,
            canAccess: { true }
        )
        #expect(!model.keepOpenForEdits())
        model.refresh()
        model.editNotes("Private draft")
        #expect(model.keepOpenForEdits())
        #expect(model.draft.notes == "Private draft")
        model.clear()
        await Task.yield()
        #expect(model.lines.isEmpty)
        #expect(model.draft.notes.isEmpty)
        #expect(!model.loading)
        #expect(!model.checkAccess())
    }
}
