import Foundation

public struct DigestRecord: Equatable, Sendable {
    public var day: String
    public var startedAt: Date
    public var endedAt: Date
    public var markdown: String
    public var model: String
    public var note: String
    public var createdAt: Date

    public init(
        day: String,
        startedAt: Date,
        endedAt: Date,
        markdown: String,
        model: String,
        note: String = "",
        createdAt: Date
    ) {
        self.day = day
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.markdown = markdown
        self.model = model
        self.note = note
        self.createdAt = createdAt
    }
}

public final class DigestStore: @unchecked Sendable {
    let database: Database

    init(database: Database) {
        self.database = database
    }

    public func save(_ record: DigestRecord) throws {
        try database.locked {
            let statement = try database.prepare(
                """
                INSERT OR REPLACE INTO digests
                    (day, started_at, ended_at, markdown, model, note, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """
            )
            try statement.bind(record.day, at: 1)
            try statement.bind(record.startedAt, at: 2)
            try statement.bind(record.endedAt, at: 3)
            try statement.bind(record.markdown, at: 4)
            try statement.bind(record.model, at: 5)
            try statement.bind(record.note, at: 6)
            try statement.bind(record.createdAt, at: 7)
            _ = try statement.step()
        }
    }

    public func digest(day: String) throws -> DigestRecord? {
        try database.locked {
            let statement = try database.prepare(
                "SELECT \(Self.columns) FROM digests WHERE day = ?"
            )
            try statement.bind(day, at: 1)
            return try statement.step() ? Self.record(from: statement) : nil
        }
    }

    public func latest() throws -> DigestRecord? {
        try all(limit: 1).first
    }

    public func all(limit: Int? = nil) throws -> [DigestRecord] {
        try database.locked {
            let statement = try database.prepare(
                "SELECT \(Self.columns) FROM digests ORDER BY started_at DESC LIMIT ?"
            )
            try statement.bind(limit ?? -1, at: 1)
            var records: [DigestRecord] = []
            while try statement.step() {
                records.append(Self.record(from: statement))
            }
            return records
        }
    }

    @discardableResult
    public func delete(from start: Date, to end: Date) throws -> Int {
        try database.locked {
            let statement = try database.prepare(
                "DELETE FROM digests WHERE \(TimeRange.overlapsSQL)"
            )
            try TimeRange.bind(start, end, to: statement)
            _ = try statement.step()
            return database.changes
        }
    }

    public func count() throws -> Int {
        try database.locked {
            let statement = try database.prepare("SELECT count(*) FROM digests")
            return try statement.step() ? statement.int(at: 0) : 0
        }
    }

    private static let columns = "day, started_at, ended_at, markdown, model, note, created_at"

    private static func record(from statement: Statement) -> DigestRecord {
        DigestRecord(
            day: statement.string(at: 0) ?? "",
            startedAt: statement.date(at: 1),
            endedAt: statement.date(at: 2),
            markdown: statement.string(at: 3) ?? "",
            model: statement.string(at: 4) ?? "",
            note: statement.string(at: 5) ?? "",
            createdAt: statement.date(at: 6)
        )
    }
}
