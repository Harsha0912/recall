import Foundation
import RecallCore

public struct Pin: Equatable, Sendable {
    public var id: Int64?
    public var time: Date
    public var app: String
    public var bundleID: String?
    public var title: String
    public var url: String?
    public var note: String?

    public init(
        id: Int64? = nil,
        time: Date,
        app: String,
        bundleID: String? = nil,
        title: String,
        url: String? = nil,
        note: String? = nil
    ) {
        self.id = id
        self.time = time
        self.app = app
        self.bundleID = bundleID
        self.title = title
        self.url = url
        self.note = note
    }
}

public final class PinStore: @unchecked Sendable {
    private let database: Database
    let hidden: ShareFilter

    init(database: Database, hidden: ShareFilter = ShareFilter()) {
        self.database = database
        self.hidden = hidden
    }

    @discardableResult
    public func insert(_ pin: Pin) throws -> Pin {
        try database.locked {
            let statement = try database.prepare(
                "INSERT INTO pins (time, app, bundle_id, title, url, note) "
                    + "VALUES (?, ?, ?, ?, ?, ?)"
            )
            try statement.bind(pin.time, at: 1)
            try statement.bind(pin.app, at: 2)
            try statement.bind(pin.bundleID, at: 3)
            try statement.bind(pin.title, at: 4)
            try statement.bind(pin.url, at: 5)
            try statement.bind(pin.note, at: 6)
            _ = try statement.step()
            var saved = pin
            saved.id = database.lastInsertRowID
            return saved
        }
    }

    public func newest(
        from start: Date = .distantPast,
        to end: Date = .distantFuture,
        limit: Int? = nil
    ) throws -> [Pin] {
        let pins: [Pin] = try database.locked {
            let statement = try database.prepare(
                "SELECT \(Self.columns) FROM pins WHERE time >= ?1 AND time < ?2 "
                    + "ORDER BY time DESC, id DESC LIMIT ?3"
            )
            try TimeRange.bind(start, end, to: statement)
            try statement.bind(limit.map { hidden.isEmpty ? $0 : $0 + 100 } ?? -1, at: 3)
            return try Self.rows(from: statement)
        }
        let shown = pins.filter { !hides($0) }
        return limit.map { Array(shown.prefix($0)) } ?? shown
    }

    public func count(before end: Date) throws -> Int {
        try database.locked {
            let statement = try database.prepare("SELECT count(*) FROM pins WHERE time < ?")
            try statement.bind(end, at: 1)
            return try statement.step() ? statement.int(at: 0) : 0
        }
    }

    func hides(_ pin: Pin) -> Bool {
        hidden.hidesScreen(bundleID: pin.bundleID, url: pin.url, at: pin.time)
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

    private static let columns = "id, time, app, bundle_id, title, url, note"

    private static func rows(from statement: Statement) throws -> [Pin] {
        var pins: [Pin] = []
        while try statement.step() {
            pins.append(
                Pin(
                    id: statement.int64(at: 0),
                    time: statement.date(at: 1),
                    app: statement.string(at: 2) ?? "",
                    bundleID: statement.string(at: 3),
                    title: statement.string(at: 4) ?? "",
                    url: statement.string(at: 5),
                    note: statement.string(at: 6)
                )
            )
        }
        return pins
    }
}
