import Foundation

public struct Pin: Equatable, Sendable {
    public var id: Int64?
    public var time: Date
    public var app: String
    public var title: String
    public var url: String?
    public var note: String?

    public init(
        id: Int64? = nil,
        time: Date,
        app: String,
        title: String,
        url: String? = nil,
        note: String? = nil
    ) {
        self.id = id
        self.time = time
        self.app = app
        self.title = title
        self.url = url
        self.note = note
    }
}

public final class PinStore: @unchecked Sendable {
    private let database: Database

    init(database: Database) {
        self.database = database
    }

    @discardableResult
    public func insert(_ pin: Pin) throws -> Pin {
        try database.locked {
            let statement = try database.prepare(
                "INSERT INTO pins (time, app, title, url, note) VALUES (?, ?, ?, ?, ?)"
            )
            try statement.bind(pin.time, at: 1)
            try statement.bind(pin.app, at: 2)
            try statement.bind(pin.title, at: 3)
            try statement.bind(pin.url, at: 4)
            try statement.bind(pin.note, at: 5)
            _ = try statement.step()
            var saved = pin
            saved.id = database.lastInsertRowID
            return saved
        }
    }

    public func newest(limit: Int? = nil) throws -> [Pin] {
        try database.locked {
            let statement = try database.prepare(
                "SELECT \(Self.columns) FROM pins ORDER BY time DESC, id DESC LIMIT ?"
            )
            try statement.bind(limit ?? -1, at: 1)
            return try Self.rows(from: statement)
        }
    }

    @discardableResult
    public func delete(from start: Date, to end: Date) throws -> Int {
        try database.locked {
            let statement = try database.prepare("DELETE FROM pins WHERE time >= ?1 AND time < ?2")
            try TimeRange.bind(start, end, to: statement)
            _ = try statement.step()
            return database.changes
        }
    }

    private static let columns = "id, time, app, title, url, note"

    private static func rows(from statement: Statement) throws -> [Pin] {
        var pins: [Pin] = []
        while try statement.step() {
            pins.append(
                Pin(
                    id: statement.int64(at: 0),
                    time: statement.date(at: 1),
                    app: statement.string(at: 2) ?? "",
                    title: statement.string(at: 3) ?? "",
                    url: statement.string(at: 4),
                    note: statement.string(at: 5)
                )
            )
        }
        return pins
    }
}
