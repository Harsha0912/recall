import Foundation
import RecallCore
import Testing

@testable import RecallStorage

private let base = Date(timeIntervalSince1970: 1_800_000_000)
private let ownMarker = "wexlaborintquad"
private let quoteMarker = "fribbentolasque"

private func quote(
    _ text: String,
    at time: Date,
    changed: Bool = false,
    record: Int64? = nil
) -> MeetingNote.Line {
    MeetingNote.Line(
        section: "todos",
        text: text,
        source: MeetingNote.Source(recordID: record, time: time, stream: "Microphone"),
        changed: changed
    )
}

private func note(
    _ id: String,
    from start: Double,
    to end: Double,
    created: Double? = nil,
    edited: Double? = nil,
    title: String = "Lanterns",
    lines: [MeetingNote.Line] = []
) -> MeetingNote {
    var note = MeetingNote(
        id: id,
        app: "webex",
        start: base + start,
        end: base + end,
        createdAt: base + (created ?? end),
        editedAt: base + (edited ?? created ?? end),
        title: title
    )
    note.content.lines = lines
    return note
}

private func ids(_ database: RecallDatabase) throws -> Set<String> {
    Set(try database.meetingNotes.newest(limit: 100).map(\.id))
}

struct MeetingNoteStoreTests {
    private let folder: URL
    private let keyStore = InMemoryKeyStore()
    private let database: RecallDatabase
    private var notes: MeetingNoteStore { database.meetingNotes }

    init() throws {
        folder = try makeTemporaryFolder("meeting-notes")
        database = try RecallDatabase.open(in: folder, keyStore: keyStore)
    }

    private func clean() { try? FileManager.default.removeItem(at: folder) }

    @Test func aHistoryWithoutNotesHasNoTableAndKeepsItsSchema() throws {
        defer { clean() }
        #expect(try notes.newest(limit: 5).isEmpty)
        #expect(try notes.note(id: "a") == nil)
        #expect(try notes.ids(from: .distantPast, to: .distantFuture).isEmpty)
        #expect(try notes.removeUnchangedQuotes(before: .distantFuture) == 0)
        _ = try database.deleteRecords(from: base, to: base + 1)
        #expect(try !Schema.hasTable("meeting_notes", in: database.database))
        let version = try database.schemaVersion()
        try notes.save(note("a", from: 0, to: 60), isStored: false)
        #expect(try Schema.hasTable("meeting_notes", in: database.database))
        #expect(try database.schemaVersion() == version)
        #expect(version == Schema.migrations.count)
    }

    @Test func everythingOnThePageComesBackAfterReopening() throws {
        defer { clean() }
        var saved = note(
            "a",
            from: 0.123_456,
            to: 60.654_321,
            title: "Lanterns ✨\nand more",
            lines: [
                quote("I'll ask", at: base + 2.345_678),
                quote("Ask", at: base + 3, changed: true, record: 7),
                MeetingNote.Line(section: "decisions", text: "Ninety", done: true),
            ]
        )
        saved.content.participants = "Guest A"
        saved.content.notes = "Order\nthe ninety"
        saved.content.usedInvite = true
        saved.content.noticed = base + 70
        try notes.save(saved, isStored: false)
        let again = try RecallDatabase.open(in: folder, keyStore: keyStore).meetingNotes
        let read = try #require(try again.note(id: "a"))
        #expect(read.content == saved.content)
        #expect(read.title == saved.title)
        #expect(try again.note(app: "webex", start: saved.start, end: saved.end)?.id == "a")
        #expect(try again.note(app: "zoom", start: saved.start, end: saved.end) == nil)
    }

    @Test func aDeletedNoteIsNeverSavedAgain() throws {
        defer { clean() }
        var saved = note("a", from: 0, to: 60)
        #expect(try notes.save(saved, isStored: false))
        try database.deleteMeetingNote(id: "a")
        #expect(database.hasPendingPurge)
        #expect(database.finishDeletion().purged)
        #expect(!database.hasPendingPurge)
        saved.title = "Back"
        #expect(try !notes.save(saved, isStored: true))
        #expect(try ids(database).isEmpty)
    }

    @Test func aDeleteTakesEveryNoteOfACallOrOfTypingInThatTime() throws {
        defer { clean() }
        for saved in [
            note("before", from: 0, to: 60), note("overlaps", from: 50, to: 110),
            note("inside", from: 120, to: 130), note("typed", from: 0, to: 60, edited: 150),
            note("after", from: 200, to: 260),
        ] {
            try notes.save(saved, isStored: false)
        }
        #expect(try notes.ids(from: base + 100, to: base + 200).count == 3)
        let deleted = try database.deleteRecords(from: base + 100, to: base + 200)
        #expect(deleted.meetingNotes == 3)
        #expect(try ids(database) == ["before", "after"])
    }

    @Test func aFailedDeleteKeepsTheNotesAndTheRest() throws {
        defer { clean() }
        try notes.save(note("a", from: 0, to: 60), isStored: false)
        try database.pins.insert(Pin(time: base + 5, app: "Notes", title: "Kept"))
        try database.database.execute(
            """
            CREATE TRIGGER refuse BEFORE DELETE ON meeting_notes
            BEGIN SELECT RAISE(ABORT, 'refused'); END
            """
        )
        #expect(throws: StorageError.self) {
            try database.deleteRecords(from: base, to: base + 100)
        }
        #expect(try ids(database) == ["a"])
        #expect(try database.pins.newest().count == 1)
    }

    @Test(arguments: [false, true])
    func deletedNotesAreGoneFromEveryPageOfTheDatabaseFiles(one: Bool) throws {
        defer { clean() }
        let url = folder.appendingPathComponent(RecallDatabase.fileName)
        let scanner = PageScanner(key: try #require(try keyStore.readKey()))
        var saved = note("a", from: 0, to: 60, lines: [quote(quoteMarker, at: base + 5)])
        saved.content.notes = "draft one \(ownMarker)"
        try notes.save(saved, isStored: false)
        saved.content.notes = "draft two \(ownMarker)"
        try notes.save(saved, isStored: true)
        let before = try scanner.pagesContaining(ownMarker, databaseURL: url)
        #expect(before.database + before.wal > 0)
        if one {
            try database.deleteMeetingNote(id: "a")
            _ = database.finishDeletion()
        } else {
            _ = try database.deleteRecords(from: base, to: base + 100)
        }
        for marker in [ownMarker, quoteMarker] {
            let after = try scanner.pagesContaining(marker, databaseURL: url)
            #expect(after.database + after.wal == 0)
        }
        #expect(!database.hasPendingPurge)
    }

    @Test func expiredQuotesAreGoneFromEveryPageOfTheDatabaseFiles() throws {
        defer { clean() }
        let url = folder.appendingPathComponent(RecallDatabase.fileName)
        let scanner = PageScanner(key: try #require(try keyStore.readKey()))
        var saved = note("a", from: 0, to: 60, lines: [quote(quoteMarker, at: base + 5)])
        saved.content.notes = ownMarker
        try notes.save(saved, isStored: false)
        let before = try scanner.pagesContaining(quoteMarker, databaseURL: url)
        #expect(before.database + before.wal > 0)
        #expect(try notes.removeUnchangedQuotes(before: base + 40) == 1)
        #expect(try database.purgeDeletedContent())
        let after = try scanner.pagesContaining(quoteMarker, databaseURL: url)
        #expect(after.database + after.wal == 0)
        let own = try scanner.pagesContaining(ownMarker, databaseURL: url)
        #expect(own.database + own.wal > 0)
    }

    @Test func onlyUnchangedQuotesExpireAndTypedWordsStay() throws {
        defer { clean() }
        try notes.save(
            note(
                "mixed",
                from: 0,
                to: 60,
                lines: [
                    quote("Old quote", at: base + 5),
                    quote("My wording", at: base + 6, changed: true),
                    MeetingNote.Line(section: "todos", text: "Mine"),
                    quote("Late quote", at: base + 50),
                ]
            ),
            isStored: false
        )
        try notes.save(
            note("quotes", from: 0, to: 20, title: " ", lines: [quote("Old", at: base + 5)]),
            isStored: false
        )
        try notes.save(note("blank", from: 0, to: 20, title: ""), isStored: false)
        #expect(try notes.removeUnchangedQuotes(before: base + 40) == 2)
        let mixed = try #require(try notes.note(id: "mixed"))
        #expect(mixed.content.lines.map(\.text) == ["My wording", "Mine", "Late quote"])
        #expect(mixed.title == "Lanterns")
        #expect(mixed.editedAt == base + 60)
        #expect(try ids(database) == ["mixed", "blank"])
        #expect(try notes.note(id: "quotes")?.content.lines.isEmpty == true)
        #expect(try notes.removeUnchangedQuotes(before: base + 40) == 0)
        #expect(try notes.note(id: "quotes") != nil)
        let later = Date() + MeetingNoteStore.emptiedRowLifetime + 60
        #expect(try notes.removeUnchangedQuotes(before: base + 40, now: later) == 0)
        #expect(try notes.note(id: "quotes") == nil)
        #expect(try ids(database) == ["mixed", "blank"])
    }

    @Test func anOpenPageKeepsNewWordsAndCannotBringExpiredQuotesBack() throws {
        defer { clean() }
        var open = note("a", from: 0, to: 20, title: "", lines: [quote("Old", at: base + 5)])
        try notes.save(open, isStored: false)
        #expect(try notes.removeUnchangedQuotes(before: base + 40) == 1)
        #expect(try ids(database).isEmpty)
        open.content.notes = "New words"
        open.content.lines.append(quote("My wording", at: base + 6, changed: true))
        #expect(try notes.save(open, isStored: true))
        let kept = try #require(try notes.note(id: "a"))
        #expect(kept.content.notes == "New words")
        #expect(kept.content.lines.map(\.text) == ["My wording"])
        #expect(try notes.removeUnchangedQuotes(before: base + 40) == 0)
        #expect(try ids(database) == ["a"])
    }

    @Test func savingLeavesOutQuotesWhoseTranscriptIsGone() throws {
        defer { clean() }
        try database.transcripts.insert(
            TranscriptRecord(
                stream: .mic,
                startedAt: base + 5.123_456,
                endedAt: base + 9,
                text: "Here"
            )
        )
        let lines = [
            quote("Here", at: base + 5.123_456, record: 900),
            quote("Gone", at: base + 12, record: 901),
            quote("My wording", at: base + 13, changed: true, record: 902),
            MeetingNote.Line(section: "todos", text: "Mine"),
        ]
        for isStored in [false, true] {
            #expect(
                try notes.save(note("a", from: 0, to: 60, lines: lines), isStored: isStored)
            )
            #expect(
                try notes.note(id: "a")?.content.lines.map(\.text)
                    == ["Here", "My wording", "Mine"]
            )
        }
        try notes.save(
            note("b", from: 0, to: 60, title: "", lines: [lines[1]]),
            isStored: false
        )
        #expect(try ids(database) == ["a"])
        #expect(try notes.note(id: "b")?.content.lines.isEmpty == true)
    }

    @Test func expiredQuotesAreMarkedForScrubbingBeforeAnythingElseRuns() throws {
        defer { clean() }
        try notes.save(
            note("a", from: 0, to: 60, lines: [quote("Old", at: base + 5)]),
            isStored: false
        )
        try database.expireMeetingQuotes(before: base)
        #expect(!database.hasPendingPurge)
        try database.expireMeetingQuotes(before: base + 40)
        #expect(database.hasPendingPurge)
        #expect(try notes.note(id: "a")?.content.lines.isEmpty == true)
    }

    @Test func aDeleteCountsOnlyTheNotesSomeoneCouldSee() throws {
        defer { clean() }
        try notes.save(
            note("empty", from: 0, to: 20, title: "", lines: [quote("Old", at: base + 5)]),
            isStored: false
        )
        try notes.save(note("a", from: 0, to: 60), isStored: false)
        #expect(try notes.removeUnchangedQuotes(before: base + 40) == 1)
        #expect(try database.deleteRecords(from: base, to: base + 100).meetingNotes == 1)
        #expect(try notes.note(id: "empty") == nil)
    }

    @Test func quotesThatLoadedLateCannotBeSavedOnceTheyExpired() throws {
        defer { clean() }
        var open = note("a", from: 0, to: 20, title: "Lanterns")
        try notes.save(open, isStored: false)
        #expect(try notes.removeUnchangedQuotes(before: base + 40) == 0)
        open.content.lines = [quote("Old", at: base + 5)]
        #expect(try notes.save(open, isStored: true))
        #expect(try notes.note(id: "a")?.content.lines.isEmpty == true)
        open.title = ""
        #expect(try notes.save(open, isStored: true))
        #expect(try ids(database).isEmpty)
    }

    @Test func theTableListDoesNotSayThatNotesExist() throws {
        defer { clean() }
        try notes.save(note("a", from: 0, to: 60), isStored: false)
        let lines = try database.tableLines()
        #expect(lines.contains { $0.contains("moments") })
        #expect(!lines.contains { $0.contains("meeting") })
    }

    @Test func clearingEmptyTranscriptsAndMediaLeavesNotesAlone() throws {
        defer { clean() }
        let clip = try database.audioSegments.insert(
            AudioSegment(
                stream: .mic,
                file: "media/a.m4a",
                startedAt: base,
                endedAt: base + 60,
                bytes: 1
            )
        )
        let saved = note("a", from: 0, to: 60, lines: [quote("Old quote", at: base + 5)])
        try notes.save(saved, isStored: false)
        for text in ["", "Old quote", "Old quote"] {
            try database.transcripts.insert(
                TranscriptRecord(
                    audioSegmentID: clip.id,
                    stream: .mic,
                    startedAt: base + 5,
                    endedAt: base + 9,
                    text: text
                )
            )
        }
        try database.transcripts.deleteEmptyTranscripts(
            audioSegmentID: try #require(clip.id),
            from: base,
            to: base + 60
        )
        _ = try database.transcripts.delete(from: base, to: base + 60)
        _ = try database.audioSegments.delete(from: base, to: base + 60)
        #expect(try notes.note(id: "a")?.content == saved.content)
    }

    @Test func aFullDiskKeepsTheLastSavedVersion() throws {
        defer { clean() }
        var saved = note("a", from: 0, to: 60)
        try notes.save(saved, isStored: false)
        let pages = try database.database.prepare("PRAGMA page_count")
        #expect(try pages.step())
        try database.database.execute("PRAGMA max_page_count = \(pages.int(at: 0))")
        try pages.reset()
        saved.title = "Longer"
        saved.content.notes = String(repeating: "Order the ninety. ", count: 5_000)
        do {
            try notes.save(saved, isStored: true)
            Issue.record("The save must fail")
        } catch {
            #expect((error as? StorageError)?.isDiskFull == true)
        }
        #expect(try notes.note(id: "a")?.title == "Lanterns")
        try database.database.execute("PRAGMA max_page_count = 1000000")
        #expect(try notes.save(saved, isStored: true))
        #expect(try notes.note(id: "a")?.content == saved.content)
    }

    @Test func aBusyDatabaseFailsTheSaveWithoutLosingTheOldVersion() throws {
        defer { clean() }
        var saved = note("a", from: 0, to: 60)
        try notes.save(saved, isStored: false)
        let other = try RecallDatabase.open(in: folder, keyStore: keyStore)
        database.database.setBusyTimeout(milliseconds: 0)
        try other.database.execute("BEGIN IMMEDIATE")
        saved.title = "Later"
        #expect(throws: StorageError.self) { try notes.save(saved, isStored: true) }
        #expect(try notes.note(id: "a")?.title == "Lanterns")
        try other.database.execute("COMMIT")
        #expect(try notes.save(saved, isStored: true))
        #expect(try other.meetingNotes.note(id: "a")?.title == "Later")
    }

    @Test func aNoteFromANewerVersionIsLeftAloneInsteadOfLost() throws {
        defer { clean() }
        try notes.save(note("a", from: 0, to: 60), isStored: false)
        try database.database.execute("UPDATE meeting_notes SET content = CAST('{}' AS BLOB)")
        #expect(throws: StorageError.self) { try notes.note(id: "a") }
        #expect(try notes.removeUnchangedQuotes(before: .distantFuture) == 0)
        #expect(try ids(database) == ["a"])
        _ = try database.deleteRecords(from: base, to: base + 100)
        #expect(try ids(database).isEmpty)
    }

    @Test(
        .enabled(if: ProcessRace.helperURL != nil),
        arguments: ["0.001", "0.02", "0.1", "0.4"]
    )
    func aCrashWhileSavingLeavesOneWholeVersion(delay: String) async throws {
        clean()
        let root = try makeTemporaryFolder("notes-crash")
        defer { try? FileManager.default.removeItem(at: root) }
        let data = root.appendingPathComponent("data")
        let keys = root.appendingPathComponent("keys")
        try FileManager.default.createDirectory(at: keys, withIntermediateDirectories: true)
        let crash = ProcessRace(
            dataDirectory: data,
            keysFolder: keys,
            environment: ["RECALL_TEST_KILL_AFTER": delay]
        )
        let output = try await crash.run("save-notes-until-killed", copies: 1)
        #expect(output == [""])
        let key = try Data(contentsOf: keys.appendingPathComponent(KeyName.database.rawValue))
        let reopened = try RecallDatabase.open(in: data, keyStore: InMemoryKeyStore(key: key))
        let survivor = try #require(try reopened.meetingNotes.note(id: "killed"))
        #expect(
            survivor.content.notes == String(repeating: "\(survivor.title) ", count: 2_000)
        )
        let check = try reopened.database.prepare("PRAGMA integrity_check")
        #expect(try check.step() && check.string(at: 0) == "ok")
    }
}
