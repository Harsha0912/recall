import Foundation

enum TimeRange {
    static let overlapsSQL = "started_at < ?2 AND ended_at > ?1"
    static let startsWithinSQL = "started_at >= ?1 AND started_at < ?2"

    static func bind(_ start: Date, _ end: Date, to statement: Statement) throws {
        try statement.bind(start, at: 1)
        try statement.bind(end, at: 2)
    }
}
