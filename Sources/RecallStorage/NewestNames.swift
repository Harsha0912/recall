import Foundation

struct NewestNames {
    static let rowsPerPage = 4_096

    private var newest: [[UInt8]: Double] = [:]
    private(set) var longest = 0.0

    static func read(
        from database: Database,
        rows: String,
        rowsPerPage: Int = rowsPerPage,
        betweenPages: () throws -> Void = { usleep(500) }
    ) throws -> NewestNames {
        var names = NewestNames()
        var after = Int64.min
        while true {
            try Task.checkCancellation()
            let last = try database.locked {
                try names.readPage(from: database, rows: rows, after: after, count: rowsPerPage)
            }
            guard let last else { return names }
            after = last
            try betweenPages()
        }
    }

    private mutating func readPage(
        from database: Database,
        rows: String,
        after: Int64,
        count: Int
    ) throws -> Int64? {
        let statement = try database.prepare(
            """
            SELECT name, max(CASE WHEN visible THEN time END), max(span), max(row_number)
            FROM (\(rows)) GROUP BY name
            """
        )
        try statement.bind(after, at: 1)
        try statement.bind(count, at: 2)
        var last: Int64?
        while try statement.step() {
            last = max(last ?? .min, statement.int64(at: 3))
            if !statement.isNull(at: 2) { longest = max(longest, statement.double(at: 2)) }
            guard let name = statement.string(at: 0), !name.isEmpty, !statement.isNull(at: 1)
            else { continue }
            let key = Array(name.utf8)
            newest[key] = max(newest[key] ?? -.infinity, statement.double(at: 1))
        }
        return last
    }

    func names(limit: Int) -> [String] {
        newest.sorted {
            $0.value != $1.value
                ? $0.value > $1.value : $0.key.lexicographicallyPrecedes($1.key)
        }
        .prefix(max(limit, 0)).map { String(decoding: $0.key, as: UTF8.self) }
    }
}
