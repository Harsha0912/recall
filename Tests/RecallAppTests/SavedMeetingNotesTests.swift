import AppKit
import Foundation
import RecallCore
import RecallStorage
import Testing
import os

@testable import RecallApp

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct SavedMeetingNotesTests {
    private func model(
        _ fixture: PanelSearchFixture,
        _ keeper: MeetingNoteKeeper,
        note: MeetingNote? = nil
    ) throws -> MeetingNotesModel {
        let model = MeetingNotesModel(
            context: fixture.context,
            range: try #require(MeetingNotesRange(start: fixture.start, end: fixture.start + 20)),
            app: .webex,
            board: NSPasteboard(name: .init("recall-saved-notes-\(UUID().uuidString)")),
            note: note,
            canAccess: { true }
        )
        if let note { keeper.opened(note.id) }
        model.keep = { keeper.keep($0, in: fixture.context.database) }
        keeper.changed = { [weak model] id, outcome in
            if model?.noteID == id { model?.saved(outcome) }
        }
        return model
    }

    private func speech(_ fixture: PanelSearchFixture) throws {
        for (second, text) in [
            (2.0, "I'll ask about the price."), (4, "Agreed, we order the ninety."),
            (6, "Who brings the hose?"),
        ] {
            try fixture.context.database.transcripts.insert(
                TranscriptRecord(
                    stream: .mic,
                    startedAt: fixture.start + second,
                    endedAt: fixture.start + second + 1,
                    text: text
                )
            )
        }
    }

    private func load(_ model: MeetingNotesModel) async throws {
        model.refresh()
        try await wait("the transcript") { !model.loading }
    }

    private func wait(_ what: String, until done: () throws -> Bool) async throws {
        for _ in 0..<12_000 {
            if try done() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Timed out waiting for \(what)")
        throw CancellationError()
    }

    private func texts(_ model: MeetingNotesModel) -> [String] {
        MeetingNotesSection.allCases.flatMap { model.draft.sections[$0] ?? [] }.map(\.text)
    }

    @Test func aPageThatIsOnlyLookedAtSavesNothing() async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        try speech(fixture)
        let keeper = MeetingNoteKeeper(pause: .milliseconds(10))
        let page = try model(fixture, keeper)
        try await load(page)
        #expect(!texts(page).isEmpty)
        #expect(!keeper.isWaiting)
        #expect(page.saving == .untouched)
        #expect(try fixture.context.database.meetingNotes.newest(limit: 5).isEmpty)
    }

    @Test func typingSavesItselfAndComesBackAsItWas() async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        try speech(fixture)
        let store = fixture.context.database.meetingNotes
        let keeper = MeetingNoteKeeper(pause: .milliseconds(20))
        let page = try model(fixture, keeper)
        try await load(page)
        let todo = try #require(page.draft.sections[.todos]?.first)
        page.toggle(todo.id, in: .todos)
        let question = try #require(page.draft.sections[.questions]?.first)
        page.set("Ask about the hose", for: question.id, in: .questions)
        page.draft.title = "Lanterns"
        page.editNotes("Ninety held.")
        #expect(page.saving == .saving)
        try await wait("the save") { page.saving == .saved }
        let exported = page.draft.export
        page.clear()

        let saved = try #require(try store.note(id: page.noteID))
        let again = try model(fixture, keeper, note: saved)
        #expect(texts(again) == ["Ask about the hose"])
        #expect(again.draft.notes == "Ninety held.")
        try await load(again)
        #expect(again.draft.export == exported)
        #expect(again.withheldQuotes == 0)
        #expect(again.feedback.isEmpty)
        #expect(!keeper.isWaiting)
        #expect(try store.note(id: page.noteID) == saved)
    }

    @Test func readingASavedNoteNeverCountsAsTyping() async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        try speech(fixture)
        let store = fixture.context.database.meetingNotes
        let keeper = MeetingNoteKeeper()
        let page = try model(fixture, keeper)
        page.draft.title = "Lanterns"
        #expect(keeper.saveNow())
        page.clear()
        let saved = try #require(try store.note(id: page.noteID))
        let again = try model(fixture, keeper, note: saved)
        try await load(again)
        #expect(!texts(again).isEmpty)
        #expect(!keeper.isWaiting)
        #expect(try store.note(id: page.noteID)?.editedAt == saved.editedAt)
    }

    @Test func quotesSaidInAHiddenAppStayOutUntilItIsShownAgain() async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        try speech(fixture)
        try fixture.context.database.moments.insert(
            Moment(
                timestamp: fixture.start + 1,
                appName: "Secret",
                bundleID: "test.Secret",
                windowTitle: "Planning",
                text: "Project planning agenda",
                source: .accessibility,
                updatedAt: fixture.start + 3.5
            )
        )
        let store = fixture.context.database.meetingNotes
        let config = fixture.context.dataDirectory.appendingPathComponent(UserSettings.fileName)
        let keeper = MeetingNoteKeeper()
        let page = try model(fixture, keeper)
        try await load(page)
        let all = texts(page)
        page.editNotes("Ninety held.")
        #expect(keeper.saveNow())
        page.clear()

        try Data(#"{"claudeHiddenBundleIDs":["test.Secret"]}"#.utf8).write(to: config)
        let hidden = try model(
            fixture,
            keeper,
            note: try #require(try store.note(id: page.noteID))
        )
        try await load(hidden)
        #expect(!texts(hidden).contains("I'll ask about the price."))
        #expect(hidden.withheldQuotes == 1)
        #expect(hidden.notices.contains(MeetingNotesModel.withheldNote))
        #expect(!hidden.draft.export.contains("ask about the price"))
        hidden.editNotes("Ninety held today.")
        #expect(keeper.saveNow())
        hidden.clear()

        try Data("{}".utf8).write(to: config)
        let shown = try model(
            fixture,
            keeper,
            note: try #require(try store.note(id: page.noteID))
        )
        try await load(shown)
        #expect(texts(shown) == all)
        #expect(shown.draft.notes == "Ninety held today.")
    }

    @Test func leavingOutAHiddenQuoteKeepsTheOtherLinesInOrder() async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let database = fixture.context.database
        for (second, text) in [(2.0, "I'll ask about the price."), (8, "I'll bring the table.")] {
            try database.transcripts.insert(
                TranscriptRecord(
                    stream: .mic,
                    startedAt: fixture.start + second,
                    endedAt: fixture.start + second + 1,
                    text: text
                )
            )
        }
        try database.moments.insert(
            Moment(
                timestamp: fixture.start + 1,
                appName: "Secret",
                bundleID: "test.Secret",
                windowTitle: "Planning",
                text: "Project planning agenda",
                source: .accessibility,
                updatedAt: fixture.start + 3.5
            )
        )
        let keeper = MeetingNoteKeeper()
        let page = try model(fixture, keeper)
        try await load(page)
        page.set("My line", for: page.add(to: .todos), in: .todos)
        #expect(keeper.saveNow())
        let all = texts(page)
        #expect(all == ["I'll ask about the price.", "I'll bring the table.", "My line"])
        page.clear()

        let config = fixture.context.dataDirectory.appendingPathComponent(UserSettings.fileName)
        try Data(#"{"claudeHiddenBundleIDs":["test.Secret"]}"#.utf8).write(to: config)
        func reopened() throws -> MeetingNotesModel {
            let saved = try #require(try database.meetingNotes.note(id: page.noteID))
            return try model(fixture, keeper, note: saved)
        }
        let hidden = try reopened()
        try await load(hidden)
        #expect(texts(hidden) == ["I'll bring the table.", "My line"])
        hidden.editNotes("Ninety held.")
        #expect(keeper.saveNow())
        hidden.clear()
        let saved = try #require(try database.meetingNotes.note(id: page.noteID))
        #expect(saved.content.lines.map(\.text) == all)
        try Data("{}".utf8).write(to: config)
        let shown = try reopened()
        try await load(shown)
        #expect(texts(shown) == all)
    }

    @Test func anEmptiedQuoteIsNotReportedAsLeftOut() async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        try speech(fixture)
        let keeper = MeetingNoteKeeper()
        let page = try model(fixture, keeper)
        try await load(page)
        let todo = try #require(page.draft.sections[.todos]?.first)
        page.set("", for: todo.id, in: .todos)
        #expect(keeper.saveNow())
        page.clear()
        for round in 1...2 {
            let saved = try #require(
                try fixture.context.database.meetingNotes.note(id: page.noteID)
            )
            let again = try model(fixture, keeper, note: saved)
            try await load(again)
            #expect(again.withheldQuotes == 0)
            #expect(texts(again).contains(""))
            again.editNotes("Round \(round)")
            #expect(keeper.saveNow())
            again.clear()
        }
    }

    @Test func aSecondQueuedSaveNeverBringsBackADeletedNote() async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let database = fixture.context.database
        let store = database.meetingNotes
        let gate = DispatchSemaphore(value: 0)
        let keeper = MeetingNoteKeeper(pause: .seconds(60)) { note, isStored, database, isWanted in
            gate.wait()
            return try database.meetingNotes.save(note, isStored: isStored, isWanted: isWanted)
        }
        let page = try model(fixture, keeper)
        for words in ["Order the ninety", "Order the ninety today"] {
            page.editNotes(words)
            #expect(!keeper.saveNow(within: 0.05))
        }
        gate.signal()
        try await wait("the first save") { try !store.newest(limit: 1).isEmpty }
        try await wait("the keeper to know") {
            keeper.isStored(page.noteID).withLock { $0 }
        }
        keeper.forgetForDeletion(from: nil)
        #expect(keeper.isWaiting)
        let deleted = try database.deleteRecords(from: fixture.start, to: .distantFuture)
        #expect(deleted.meetingNotes == 1)
        gate.signal()
        await keeper.settled()
        #expect(try store.newest(limit: 5).isEmpty)
        try await wait("the page to hear about it") { !keeper.isWaiting }
    }

    @Test func aNoteDeletedElsewhereNeverComesBack() async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let store = fixture.context.database.meetingNotes
        let keeper = MeetingNoteKeeper()
        let page = try model(fixture, keeper)
        page.editNotes("Order the ninety")
        #expect(keeper.saveNow())
        var outcomes: [MeetingNoteOutcome] = []
        keeper.changed = { outcomes.append($1) }
        _ = try fixture.context.database.deleteRecords(
            from: fixture.start,
            to: .distantFuture
        )
        page.editNotes("Order the ninety today")
        #expect(keeper.saveNow())
        #expect(outcomes == [.deleted])
        page.editNotes("Order the ninety tomorrow")
        #expect(!keeper.isWaiting)
        #expect(try store.newest(limit: 5).isEmpty)
    }

    @Test func aFailedSaveIsKeptAndTriedAgain() async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let failing = OSAllocatedUnfairLock(initialState: true)
        let keeper = MeetingNoteKeeper(
            pause: .milliseconds(10),
            retry: .milliseconds(30)
        ) { note, isStored, database, isWanted in
            if failing.withLock({ $0 }) {
                throw StorageError.sqlite(code: 13, message: "full")
            }
            return try database.meetingNotes.save(note, isStored: isStored, isWanted: isWanted)
        }
        let page = try model(fixture, keeper)
        page.editNotes("Order the ninety")
        try await wait("the failure") { page.saving == .failed(full: true) }
        #expect(!keeper.saveNow())
        page.editNotes("Order the ninety today")
        #expect(page.saving == .failed(full: true))
        page.clear()
        #expect(keeper.waitingNotes.first?.content.notes == "Order the ninety today")
        failing.withLock { $0 = false }
        try await wait("the retry") { !keeper.isWaiting }
        let saved = try fixture.context.database.meetingNotes.note(id: page.noteID)
        #expect(saved?.content.notes == "Order the ninety today")
    }

    @Test func aStuckDatabaseHoldsTheAppForOnlyAMoment() async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let stuck = DispatchSemaphore(value: 0)
        let keeper = MeetingNoteKeeper(pause: .seconds(60)) { note, isStored, database, isWanted in
            stuck.wait()
            stuck.signal()
            return try database.meetingNotes.save(note, isStored: isStored, isWanted: isWanted)
        }
        let page = try model(fixture, keeper)
        page.editNotes("Order the ninety")
        let started = ContinuousClock.now
        #expect(!keeper.saveNow(within: 0.2))
        #expect(started.duration(to: .now) < .seconds(60))
        #expect(keeper.isWaiting)
        stuck.signal()
        try await wait("the late save") { !keeper.isWaiting }
        #expect(page.saving == .saved)
        await keeper.settled()
        let saved = try fixture.context.database.meetingNotes.note(id: page.noteID)
        #expect(saved?.content.notes == "Order the ninety")
    }

    @Test(arguments: ["discard", "delete"])
    func aLateSaveNeverBringsBackADroppedNote(how: String) async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let stuck = DispatchSemaphore(value: 0)
        let keeper = MeetingNoteKeeper(pause: .seconds(60)) { note, isStored, database, isWanted in
            stuck.wait()
            return try database.meetingNotes.save(note, isStored: isStored, isWanted: isWanted)
        }
        let page = try model(fixture, keeper)
        page.editNotes("Order the ninety")
        #expect(!keeper.saveNow(within: 0.1))
        if how == "discard" {
            keeper.forget(page.noteID)
        } else {
            keeper.forgetForDeletion(from: nil)
        }
        stuck.signal()
        await keeper.settled()
        try await Task.sleep(for: .milliseconds(50))
        #expect(!keeper.isWaiting)
        #expect(try fixture.context.database.meetingNotes.newest(limit: 5).isEmpty)
    }

    @Test func aClockSetBackStillOpensASavedNote() throws {
        let start = Date() + 3_600
        let note = MeetingNote(
            app: "webex",
            start: start,
            end: start + 60,
            createdAt: start,
            editedAt: start
        )
        #expect(MeetingNotesRange(start: start, end: start + 60) == nil)
        #expect(MeetingNotesRange(note: note)?.end == start + 60)
    }

    @Test func steadyTypingIsStillSavedWithinTheLongestWait() async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let store = fixture.context.database.meetingNotes
        let keeper = MeetingNoteKeeper(pause: .seconds(60), longestWait: .milliseconds(100))
        let page = try model(fixture, keeper)
        for word in 0..<24_000 {
            page.editNotes("Word \(word)")
            try await Task.sleep(for: .milliseconds(5))
            if try !store.newest(limit: 1).isEmpty { return }
        }
        Issue.record("Nothing was saved while typing went on")
    }

    @Test func deletingOneNoteDropsWhatWasStillWaiting() async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let database = fixture.context.database
        let keeper = MeetingNoteKeeper(pause: .milliseconds(10))
        let page = try model(fixture, keeper)
        page.editNotes("Order the ninety")
        #expect(keeper.saveNow())
        page.editNotes("Order the ninety today")
        var deleted: Bool?
        keeper.delete(page.noteID, from: database) { deleted = (try? $0.get()) != nil }
        page.editNotes("Order the ninety tomorrow")
        try await wait("the delete") { deleted != nil }
        try await Task.sleep(for: .milliseconds(50))
        #expect(deleted == true)
        #expect(!keeper.isWaiting)
        #expect(try database.meetingNotes.newest(limit: 5).isEmpty)
    }

    @Test func notesAreSavedWhileADeletedOneIsStillBeingScrubbed() async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let database = fixture.context.database
        let gate = DispatchSemaphore(value: 0)
        let keeper = MeetingNoteKeeper(
            pause: .seconds(60),
            scrub: {
                gate.wait()
                return $0.finishDeletion()
            }
        )
        let first = try model(fixture, keeper)
        first.editNotes("Order the ninety")
        #expect(keeper.saveNow(within: 60))
        var events: [String] = []
        keeper.delete(first.noteID, from: database, removed: { events.append("removed") }) { _ in
            events.append("done")
        }
        try await wait("the delete") { events == ["removed"] }
        #expect(database.hasPendingPurge)
        let second = try model(fixture, keeper)
        second.editNotes("Bring the hose")
        #expect(keeper.saveNow(within: 60))
        await keeper.settled()
        #expect(try database.meetingNotes.newest(limit: 5).map(\.id) == [second.noteID])
        #expect(events == ["removed"])
        gate.signal()
        try await wait("the scrub") { events == ["removed", "done"] }
        #expect(!database.hasPendingPurge)
    }

    @Test func acceptedInvitationNamesOpenAgainWithoutCalendarAccess() throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        var note = MeetingNote(
            app: "webex",
            start: fixture.start,
            end: fixture.start + 20,
            createdAt: fixture.start + 20,
            editedAt: fixture.start + 20,
            title: "Lanterns"
        )
        note.content.usedInvite = true
        note.content.participants = "Guest A"
        let page = try model(fixture, MeetingNoteKeeper(), note: note)
        #expect(page.checkAccess())
        #expect(page.draft.usedInvite)
        #expect(page.draft.participants == "Guest A")
    }

    @Test func theDeleteQuestionSaysHowManyCallsLoseTheirNotes() {
        #expect(DeleteDialogs.notesWarning(calls: 0).isEmpty)
        #expect(DeleteDialogs.notesWarning(calls: 1).contains("your notes from 1 call."))
        #expect(DeleteDialogs.notesWarning(calls: 3).contains("your notes from 3 calls."))
        #expect(DeleteDialogs.notesWarning(calls: nil).contains("any call in that time"))
    }

    @Test func theMenuListsSavedMeetingsAndHidesThemWhileLocked() throws {
        let utc = try #require(TimeZone(identifier: "UTC"))
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        func heading(_ title: String, _ id: String = "a") -> MeetingNoteHeading {
            MeetingNoteHeading(id: id, app: "webex", start: start, title: title)
        }
        let locale = Locale(identifier: "en_US")
        func shown(_ title: String) -> String {
            heading(title).menuTitle(locale: locale, timeZone: utc)
        }
        #expect(shown(" Lantern\nreview ").hasPrefix("Lantern review · Nov 14"))
        #expect(shown(" ").hasPrefix("Webex · Nov 14"))
        #expect(shown(String(repeating: "a", count: 90)).count < 70)

        var state = MenuState()
        state.isDatabaseOpen = true
        func menu() -> [MenuEntry]? {
            for case .submenu("Meeting Notes", let entries) in MenuModel.entries(for: state) {
                return entries
            }
            return nil
        }
        #expect(menu() == nil)
        state.savedMeetings = (0..<12).map { heading("Call \($0)", "\($0)") }
        let entries = try #require(menu())
        #expect(entries.count == MenuModel.recentMeetings + 2)
        guard case .button(let first) = entries[0], case .submenu("Older", let older) = entries[11]
        else {
            Issue.record("The menu has the wrong shape")
            return
        }
        #expect(first.action == .openMeetingNotes("0"))
        #expect(older.count == 2)
        state.isAway = true
        #expect(menu() == nil)
    }
}
