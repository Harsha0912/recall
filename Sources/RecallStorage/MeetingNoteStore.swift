import Foundation

public final class MeetingNoteStore: @unchecked Sendable {
    static let table = "meeting_notes"
    private static let inRange =
        "((started_at < ?2 AND ended_at > ?1) OR (created_at < ?2 AND edited_at >= ?1))"
    private static let columns =
        "id, app, started_at, ended_at, created_at, edited_at, title, content"

    private let database: Database

    init(database: Database) {
        self.database = database
    }

    @discardableResult
    public func save(
        _ note: MeetingNote,
        isStored: Bool,
        isWanted: () -> Bool = { true }
    ) throws -> Bool {
        try database.inWriteScope {
            guard isWanted() else { throw CancellationError() }
            if let quotesFrom = try quotesFrom(of: note.id) {
                try update(note, quotesFrom: quotesFrom)
                return true
            }
            guard !isStored else { return false }
            try insert(note)
            return true
        }
    }

    private func quotesFrom(of id: String) throws -> Date? {
        guard try exists() else { return nil }
        let row = try database.prepare("SELECT quotes_from FROM meeting_notes WHERE id = ?")
        try row.bind(id, at: 1)
        return try row.step() ? row.date(at: 0) : nil
    }

    private func update(_ note: MeetingNote, quotesFrom: Date) throws {
        var content = note.content
        content.lines.removeAll { $0.isUnchangedQuote(before: quotesFrom) }
        content.lines = try content.lines.filter(hasTranscript)
        let isEmptied = Self.isEmptied(content, from: note)
        let update = try database.prepare(
            "UPDATE meeting_notes SET edited_at = max(edited_at, ?2), title = ?3, "
                + "content = ?4, emptied_at = ?5 WHERE id = ?1"
        )
        try update.bind(note.id, at: 1)
        try update.bind(note.editedAt, at: 2)
        try update.bind(note.title, at: 3)
        try update.bind(JSONEncoder().encode(content), at: 4)
        try update.bind(isEmptied ? note.editedAt : nil, at: 5)
        _ = try update.step()
    }

    private static func isEmptied(_ content: MeetingNote.Content, from note: MeetingNote) -> Bool {
        content.lines.count < note.content.lines.count && content.isEmpty(title: note.title)
    }

    private func hasTranscript(_ line: MeetingNote.Line) throws -> Bool {
        guard line.isUnchangedQuote, let source = line.source, source.recordID != nil
        else { return true }
        let row = try database.prepare(
            "SELECT 1 FROM transcript_segments WHERE started_at BETWEEN ?1 AND ?2 LIMIT 1"
        )
        try row.bind(source.time - 0.001, at: 1)
        try row.bind(source.time + 0.001, at: 2)
        return try row.step()
    }

    private func insert(_ note: MeetingNote) throws {
        var content = note.content
        content.lines = try content.lines.filter(hasTranscript)
        try database.execute(
            """
            CREATE TABLE IF NOT EXISTS meeting_notes (
                id          TEXT PRIMARY KEY NOT NULL,
                app         TEXT NOT NULL,
                started_at  REAL NOT NULL,
                ended_at    REAL NOT NULL,
                created_at  REAL NOT NULL,
                edited_at   REAL NOT NULL,
                title       TEXT NOT NULL,
                content     BLOB NOT NULL,
                quotes_from REAL NOT NULL DEFAULT 0,
                emptied_at  REAL
            )
            """
        )
        let insert = try database.prepare(
            "INSERT INTO meeting_notes (\(Self.columns), emptied_at) "
                + "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)"
        )
        try insert.bind(note.id, at: 1)
        try insert.bind(note.app, at: 2)
        try insert.bind(note.start, at: 3)
        try insert.bind(note.end, at: 4)
        try insert.bind(note.createdAt, at: 5)
        try insert.bind(note.editedAt, at: 6)
        try insert.bind(note.title, at: 7)
        try insert.bind(JSONEncoder().encode(content), at: 8)
        try insert.bind(Self.isEmptied(content, from: note) ? note.editedAt : nil, at: 9)
        _ = try insert.step()
    }

    public func note(id: String) throws -> MeetingNote? {
        try notes(where: "id = ?1") { try $0.bind(id, at: 1) }.first
    }

    public func note(app: String, start: Date, end: Date) throws -> MeetingNote? {
        try notes(
            where: "app = ?1 AND abs(started_at - ?2) < 0.001 AND abs(ended_at - ?3) < 0.001"
        ) {
            try $0.bind(app, at: 1)
            try $0.bind(start, at: 2)
            try $0.bind(end, at: 3)
        }.first
    }

    public func newest(limit: Int) throws -> [MeetingNoteHeading] {
        try database.locked {
            guard try exists() else { return [] }
            let statement = try database.prepare(
                "SELECT id, app, started_at, title FROM meeting_notes WHERE emptied_at IS NULL "
                    + "ORDER BY started_at DESC, id LIMIT ?"
            )
            try statement.bind(limit, at: 1)
            var headings: [MeetingNoteHeading] = []
            while try statement.step() {
                headings.append(
                    MeetingNoteHeading(
                        id: statement.string(at: 0) ?? "",
                        app: statement.string(at: 1) ?? "",
                        start: statement.date(at: 2),
                        title: statement.string(at: 3) ?? ""
                    )
                )
            }
            return headings
        }
    }

    public func ids(from start: Date, to end: Date) throws -> Set<String> {
        try database.locked {
            guard try exists() else { return [] }
            let statement = try database.prepare(
                "SELECT id FROM meeting_notes WHERE emptied_at IS NULL AND \(Self.inRange)"
            )
            try TimeRange.bind(start, end, to: statement)
            var ids: Set<String> = []
            while try statement.step() { ids.insert(statement.string(at: 0) ?? "") }
            return ids
        }
    }

    func delete(from start: Date, to end: Date) throws -> Int {
        try database.locked {
            let listed = try ids(from: start, to: end).count
            guard try exists() else { return 0 }
            let statement = try database.prepare(
                "DELETE FROM meeting_notes WHERE \(Self.inRange)"
            )
            try TimeRange.bind(start, end, to: statement)
            _ = try statement.step()
            return listed
        }
    }

    func delete(id: String) throws {
        try database.locked {
            guard try exists() else { return }
            let statement = try database.prepare("DELETE FROM meeting_notes WHERE id = ?")
            try statement.bind(id, at: 1)
            _ = try statement.step()
        }
    }

    static let emptiedRowLifetime: TimeInterval = 7 * 24 * 60 * 60

    @discardableResult
    public func removeUnchangedQuotes(before cutoff: Date, now: Date = Date()) throws -> Int {
        try database.inWriteScope {
            guard try exists() else { return 0 }
            let clear = try database.prepare("DELETE FROM meeting_notes WHERE emptied_at < ?")
            try clear.bind(now.addingTimeInterval(-Self.emptiedRowLifetime), at: 1)
            _ = try clear.step()
            let expire = try database.prepare(
                "UPDATE meeting_notes SET quotes_from = max(quotes_from, ?1) WHERE started_at < ?1"
            )
            try expire.bind(cutoff, at: 1)
            _ = try expire.step()
            let old = try notes(where: "started_at < ?1", skipsUnreadable: true) {
                try $0.bind(cutoff, at: 1)
            }
            let update = try database.prepare(
                "UPDATE meeting_notes SET content = ?2, emptied_at = ?3 WHERE id = ?1"
            )
            var removed = 0
            for note in old {
                var content = note.content
                content.lines.removeAll { $0.isUnchangedQuote(before: cutoff) }
                guard content.lines.count < note.content.lines.count else { continue }
                removed += note.content.lines.count - content.lines.count
                try update.reset()
                try update.bind(note.id, at: 1)
                try update.bind(JSONEncoder().encode(content), at: 2)
                try update.bind(content.isEmpty(title: note.title) ? now : nil, at: 3)
                _ = try update.step()
            }
            return removed
        }
    }

    private func exists() throws -> Bool {
        try Schema.hasTable(Self.table, in: database)
    }

    private func notes(
        where condition: String,
        skipsUnreadable: Bool = false,
        bind: (Statement) throws -> Void
    ) throws -> [MeetingNote] {
        try database.locked {
            guard try exists() else { return [] }
            let statement = try database.prepare(
                "SELECT \(Self.columns) FROM meeting_notes WHERE \(condition) "
                    + "ORDER BY edited_at DESC, id"
            )
            try bind(statement)
            var notes: [MeetingNote] = []
            while try statement.step() {
                guard
                    let content = try? JSONDecoder().decode(
                        MeetingNote.Content.self,
                        from: statement.data(at: 7)
                    )
                else {
                    if skipsUnreadable { continue }
                    throw StorageError.corruptRow("meeting note")
                }
                notes.append(
                    MeetingNote(
                        id: statement.string(at: 0) ?? "",
                        app: statement.string(at: 1) ?? "",
                        start: statement.date(at: 2),
                        end: statement.date(at: 3),
                        createdAt: statement.date(at: 4),
                        editedAt: statement.date(at: 5),
                        title: statement.string(at: 6) ?? "",
                        content: content
                    )
                )
            }
            return notes
        }
    }
}

extension RecallDatabase {
    public func deleteMeetingNote(id: String) throws {
        try inTransaction {
            try markPurgePending()
            try meetingNotes.delete(id: id)
            try BackupRetirement.enqueue(in: database, directory: directory)
        }
    }

    public func finishDeletion() -> DeletedRecords {
        var deleted = DeletedRecords()
        finish(&deleted)
        return deleted
    }

    public func expireMeetingQuotes(before cutoff: Date, now: Date = Date()) throws {
        try inTransaction {
            let removed = try meetingNotes.removeUnchangedQuotes(before: cutoff, now: now)
            if removed > 0 { try markPurgePending() }
        }
    }
}
