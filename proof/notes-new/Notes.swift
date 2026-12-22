import Foundation
import RecallKit

@testable import RecallStorage

private func note(_ id: String, start: Date) -> MeetingNote {
    var note = MeetingNote(
        id: id,
        app: "webex",
        start: start,
        end: start + 600,
        createdAt: start + 600,
        editedAt: start + 700,
        title: "Generated \(id)"
    )
    note.content.notes = "typed for \(id)"
    note.content.participants = "Guest A"
    note.content.edited = true
    note.content.filled = true
    note.content.lines = [
        MeetingNote.Line(
            section: "todos",
            text: "\(id) call words",
            source: MeetingNote.Source(recordID: 1, time: start + 5, stream: "Microphone")
        ),
        MeetingNote.Line(section: "decisions", text: "typed line \(id)", done: true),
    ]
    return note
}

private func expected(_ now: Date) -> [MeetingNote] {
    [note("old", start: now - 100 * 86_400), note("recent", start: now - 1_800)]
}

@MainActor func saveNotes(now: Date) throws {
    let database = try RecallDatabase.open(in: folder, keyStore: store)
    for note in expected(now) {
        try database.transcripts.insert(speech("\(note.id) call words", at: note.start + 5))
        check("new saves the \(note.id) note", try database.meetingNotes.save(note, isStored: false))
    }
    try database.transcripts.insert(speech("week old words", at: now - 7 * 86_400))
    check("schema is 10 after saving notes", try database.schemaVersion() == 10)
}

@MainActor func checkNotes(now: Date) throws {
    let database = try RecallDatabase.open(in: folder, keyStore: store)
    let notes = database.meetingNotes
    check("new opens the history again, schema 10", try database.schemaVersion() == 10)
    check("integrity after older Recall", try integrity(database) == "ok")
    for note in expected(now) {
        let found = try notes.note(id: note.id)
        check(
            "\(note.id) note is whole after older Recall (known limit)",
            found?.content == note.content && found?.title == note.title
        )
    }
    let deleted = try deleteLastHour(database)
    check("new Delete Recent removes one note", deleted.records.meetingNotes == 1)
    check("new Delete Recent finishes", deleted.records.purged && !deleted.hasFailures)
    check("new Delete Recent also removes the older copy", DatabaseUpgrade.backups(in: folder).isEmpty)
    check("the old note is the one left", try notes.newest(limit: 10).map(\.id) == ["old"])
    _ = try cleanUp(database)
    let left = try notes.note(id: "old")
    check(
        "new cleanup drops the old quote and keeps typed words",
        left?.content.lines.map(\.text) == ["typed line old"]
            && left?.content.notes == "typed for old"
    )
    check("integrity at the end", try integrity(database) == "ok")
}
