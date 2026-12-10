import Foundation

/// The one rule for "does this row fall in the range `start..<end`?",
/// shared by every store so they all agree.
///
/// A row with a start and an end time overlaps when it starts before the
/// range ends and ends after the range starts. The SQL expects the row's
/// columns to be called `started_at` and `ended_at`, and binds the range
/// as `?1` (start) and `?2` (end).
enum TimeRange {
    static let overlapsSQL = "started_at < ?2 AND ended_at > ?1"

    static func bind(_ start: Date, _ end: Date, to statement: Statement) throws {
        try statement.bind(start, at: 1)
        try statement.bind(end, at: 2)
    }
}
