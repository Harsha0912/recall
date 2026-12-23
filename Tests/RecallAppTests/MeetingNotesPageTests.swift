import AppKit
import Foundation
import RecallCore
import RecallProcessTestSupport
import RecallStorage
import Testing

@testable import RecallApp

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct MeetingNotesPageTests {
    private func loaded(
        _ fixture: PanelSearchFixture,
        board: NSPasteboard = NSPasteboard(name: .init("recall-page-tests-\(UUID().uuidString)"))
    ) async throws -> MeetingNotesModel {
        let start = fixture.start
        for (second, stream, text) in [
            (2, AudioStream.system, "I'll ask about the price."),
            (4, .mic, "Agreed, we order the ninety."),
            (6, .system, "Who brings the hose?"),
        ] {
            try fixture.context.database.transcripts.insert(
                TranscriptRecord(
                    stream: stream,
                    startedAt: start.addingTimeInterval(Double(second)),
                    endedAt: start.addingTimeInterval(Double(second) + 1),
                    text: text
                )
            )
        }
        let model = MeetingNotesModel(
            context: fixture.context,
            range: try #require(MeetingNotesRange(start: start, end: start + 20)),
            app: .webex,
            board: board,
            canAccess: { true }
        )
        model.refresh()
        try await waitUntil("the notes to load") { !model.loading }
        return model
    }

    @Test func quotesLandUnderTheirHeadingsAndCopyWithExactTimes() async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let model = try await loaded(fixture)
        #expect(!model.hasUncopiedEdits)
        let todo = try #require(model.draft.sections[.todos]?.first)
        model.toggle(todo.id, in: .todos)
        let question = try #require(model.draft.sections[.questions]?.first)
        model.set("Ask who brings the hose", for: question.id, in: .questions)
        model.draft.title = "Lanterns"
        model.editNotes("Ninety held.")
        #expect(
            model.draft.export == """
                Lanterns
                Unverified excerpts for review. English cues may miss other languages.

                ## To-dos
                - [x] “I'll ask about the price.” [2023-11-14T22:13:22.000Z · System audio]

                ## Decisions
                - “Agreed, we order the ninety.” [2023-11-14T22:13:24.000Z · Microphone]

                ## Questions
                - Ask who brings the hose [edited, from 2023-11-14T22:13:26.000Z · System audio]

                ## Notes
                Ninety held.
                """
        )
        model.clear()
        #expect(model.draft == MeetingNotesDraft())
    }

    @Test func everyKindOfRowEditCountsAsAnEditAndSurvivesARefresh() async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let changes: [(MeetingNotesModel) throws -> Void] = [
            { $0.toggle(try #require($0.draft.sections[.todos]?.first).id, in: .todos) },
            {
                let row = try #require($0.draft.sections[.decisions]?.first)
                $0.set("Order the ninety", for: row.id, in: .decisions)
            },
            { $0.set("Bring the table", for: $0.add(to: .todos), in: .todos) },
        ]
        for change in changes {
            let model = try await loaded(fixture)
            #expect(!model.keepOpenForEdits())
            try change(model)
            let edited = model.draft
            #expect(model.hasUncopiedEdits)
            #expect(model.keepOpenForEdits())
            model.refresh()
            #expect(model.draft == edited)
            try await waitUntil("the notes to load") { !model.loading }
            #expect(model.draft == edited)
            model.copy(notes: true)
            #expect(!model.hasUncopiedEdits)
            model.clear()
        }
    }

    @Test func newRowsFollowTheCurrentOneAndOnlyBlankRowsCanBeRemoved() async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let model = try await loaded(fixture)
        let first = try #require(model.draft.sections[.todos]?.first)
        let added = model.add(to: .todos, after: first.id)
        #expect(model.draft.sections[.todos]?.map(\.id) == [first.id, added])
        #expect(model.removeBlank(first.id, in: .todos) == nil)
        #expect(model.removeBlank(added, in: .todos) == first.id)
        #expect(model.draft.sections[.todos]?.map(\.id) == [first.id])
        model.clear()
    }

    @Test func aLineAddedWhileTheTranscriptLoadsStaysBesideTheQuotes() async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        try fixture.audio(2)
        let model = MeetingNotesModel(
            context: fixture.context,
            range: try #require(MeetingNotesRange(start: fixture.start, end: fixture.start + 20)),
            app: .webex,
            canAccess: { true }
        )
        model.refresh()
        let mine = model.add(to: .todos)
        model.set("Bring the table", for: mine, in: .todos)
        model.editNotes("Ninety held.")
        try await waitUntil("the notes to load") { !model.loading }
        #expect(model.draft.sections[.todos]?.contains { $0.id == mine } == true)
        #expect(model.draft.sections.values.joined().contains { $0.source != nil })
        #expect(model.draft.notes == "Ninety held.")
        #expect(model.hasUncopiedEdits)
        model.clear()
    }

    @Test func aRefreshKeepsUntouchedRowsInPlaceAndSaysWhenSpeechArrivedLate() async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let model = try await loaded(fixture)
        let rows = model.draft.sections.mapValues { $0.map(\.id) }
        model.draft.title = "Lanterns"
        model.refresh()
        #expect(!model.copy(notes: true))
        try await waitUntil("the notes to load") { !model.loading }
        #expect(model.copy(notes: true))
        #expect(model.draft.sections.mapValues { $0.map(\.id) } == rows)
        model.toggle(try #require(rows[.todos]?.first), in: .todos)
        let edited = model.draft
        try fixture.audio(9)
        model.refresh()
        try await waitUntil("the notes to load") { !model.loading }
        #expect(model.draft == edited)
        #expect(model.feedback == "Your edits were kept. New speech is in the transcript.")
        model.clear()
    }

    @Test func lostSoundReachesTheCopyOfAnEditedDraft() async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        _ = try await loaded(fixture)
        var incomplete = false
        let model = MeetingNotesModel(
            context: fixture.context,
            range: try #require(MeetingNotesRange(start: fixture.start, end: fixture.start + 20)),
            app: .webex,
            isIncomplete: { incomplete },
            canAccess: { true }
        )
        model.refresh()
        try await waitUntil("the notes to load") { !model.loading }
        model.toggle(try #require(model.draft.sections[.todos]?.first).id, in: .todos)
        #expect(!model.draft.export.contains("Only part of the transcript was available."))
        incomplete = true
        model.checkCoverage()
        #expect(model.draft.export.contains("Only part of the transcript was available."))
        try await waitUntil("the notes to load") { !model.loading }
        #expect(model.draft.export.contains("Only part of the transcript was available."))
        #expect(model.draft.sections[.todos]?.first?.done == true)
        model.clear()
    }

    @Test func missingPeopleAreNamedAboveTheFoldedTranscript() async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let model = MeetingNotesModel(
            context: fixture.context,
            range: try #require(MeetingNotesRange(start: fixture.start, end: fixture.start + 20)),
            app: .meet,
            microphoneOnly: true,
            isIncomplete: { true },
            canAccess: { true }
        )
        #expect(model.notices.contains(MeetingNotesModel.incompleteNote))
        #expect(model.notices.contains { $0.contains("other people may be missing") })
        model.refresh()
        try await waitUntil("the notes to load") { !model.loading }
        #expect(model.notices.contains { $0.contains("No permitted transcript found") })
        model.clear()
    }

    @Test func soundThatWasOnForPartOfTheCallIsNamedOnThePageAndInTheContext() async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let model = MeetingNotesModel(
            context: fixture.context,
            range: try #require(MeetingNotesRange(start: fixture.start, end: fixture.start + 20)),
            app: .meet,
            soundCameLate: true,
            isIncomplete: { true },
            canAccess: { true }
        )
        model.refresh()
        try await waitUntil("the notes to load") { !model.loading }
        let late =
            "Coverage is incomplete. Google Meet’s sound was on for only part of this call, so other people may be missing."
        #expect(model.warnings == [MeetingNotesModel.silentNote, late])
        #expect(model.notices.starts(with: model.warnings))
        let context = model.contextText
        #expect(context.contains(late))
        #expect(context.contains(MeetingNotesModel.silentNote))
        model.clear()
    }

    @Test func windowTimesAreLocal() throws {
        let start = Date(timeIntervalSince1970: 1_797_886_836.672)
        let range = try #require(
            MeetingNotesRange(start: start, end: start + 120, now: start + 120)
        )
        let locale = Locale(identifier: "en_US")
        let pacific = try #require(TimeZone(identifier: "America/Los_Angeles"))
        func plain(_ text: String) -> String {
            text.map { $0.isWhitespace ? " " : String($0) }.joined()
        }
        let shown = plain(range.shown(locale: locale, timeZone: pacific))
        #expect(shown.contains("December 21") && shown.contains("1:02 PM"))
        #expect(
            plain(MeetingNotesRange.clock(start, locale: locale, timeZone: pacific)) == "1:00:36 PM"
        )
    }
}
