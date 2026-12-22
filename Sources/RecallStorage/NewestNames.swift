import Foundation

struct NewestNames {
    static let rowsPerPage = 4_096

    private var newest: [[UInt8]: Double] = [:]
    private(set) var longest = 0.0
    private var lastRow = Int64.min

    static func read(
        from database: Database,
        rows: String,
        continuing known: NewestNames = NewestNames(),
        rowsPerPage: Int = rowsPerPage,
        betweenPages: () throws -> Void = { usleep(500) }
    ) throws -> NewestNames {
        var names = known
        while true {
            try Task.checkCancellation()
            let more = try database.locked {
                try names.readPage(from: database, rows: rows, count: rowsPerPage)
            }
            guard more else { return names }
            try betweenPages()
        }
    }

    private mutating func readPage(
        from database: Database,
        rows: String,
        count: Int
    ) throws -> Bool {
        let statement = try database.prepare(
            """
            SELECT name, max(CASE WHEN visible THEN time END), max(span), max(row_number)
            FROM (\(rows)) GROUP BY name
            """
        )
        try statement.bind(lastRow, at: 1)
        try statement.bind(count, at: 2)
        var found = false
        while try statement.step() {
            found = true
            lastRow = max(lastRow, statement.int64(at: 3))
            if !statement.isNull(at: 2) { longest = max(longest, statement.double(at: 2)) }
            guard let name = statement.string(at: 0), !name.isEmpty, !statement.isNull(at: 1)
            else { continue }
            let key = Array(name.utf8)
            newest[key] = max(newest[key] ?? -.infinity, statement.double(at: 1))
        }
        return found
    }

    func names(limit: Int) -> [String] {
        newest.sorted {
            $0.value != $1.value
                ? $0.value > $1.value : $0.key.lexicographicallyPrecedes($1.key)
        }
        .prefix(max(limit, 0)).map { String(decoding: $0.key, as: UTF8.self) }
    }
}
