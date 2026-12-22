import Foundation
import RecallCore
import SQLCipher

extension MomentStore {
    func shownSQL(_ table: String) throws -> String {
        try HiddenFunction.shownSQL(hidden, table: table)
    }
}

extension VideoStore {
    func shownSQL() throws -> String {
        guard !hidden.isEmpty else { return "1" }
        let shown = try HiddenFunction.shownSQL(hidden, table: "m.", alsoAt: "frames.captured_at")
        return "EXISTS (SELECT 1 FROM moments AS m "
            + "WHERE m.rowid = frames.moment_rowid AND \(shown))"
    }
}

extension RecallDatabase {
    public func hiding(_ filter: ShareFilter) -> RecallDatabase {
        RecallDatabase(
            sharing: self,
            moments: MomentStore(database: database, hidden: filter),
            pins: PinStore(database: database, hidden: filter),
            video: VideoStore(database: database, hidden: filter, coverage: video.coverage)
        )
    }
}

enum HiddenFunction {
    static let name = "recall_hides"

    private static let cache = RulesCache()

    static func shownSQL(_ filter: ShareFilter, table: String, alsoAt: String? = nil) throws
        -> String
    {
        guard !filter.isEmpty else { return "1" }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var plain = filter
        plain.windowCopies = nil
        let rules = String(decoding: try encoder.encode(plain), as: UTF8.self)
        let quoted = rules.replacingOccurrences(of: "'", with: "''")
        let prefix = "NOT \(name)('\(quoted)', \(table)bundle_id, \(table)url, "
        let shown = prefix + "\(table)timestamp, coalesce(\(table)updated_at, \(table)timestamp))"
        let copies = copiesSQL(filter, table: table)
        guard let alsoAt, !filter.intervals.isEmpty else { return "(\(shown)\(copies))" }
        return "(\(shown) AND " + prefix + "\(alsoAt), \(alsoAt))\(copies))"
    }

    private static func copiesSQL(_ filter: ShareFilter, table: String) -> String {
        guard let copies = filter.windowCopies, !filter.hidesRecallItself else { return "" }
        return " OR (\(table)bundle_id = '\(OwnApp.bundleID)'"
            + " AND \(table)rowid > \(copies.after) AND \(table)rowid <= \(copies.through)"
            + " AND EXISTS (SELECT 1 FROM moments AS newest_copy"
            + " WHERE newest_copy.rowid = \(copies.through)"
            + " AND newest_copy.id = '\(copies.newest.uuidString)'))"
    }

    static func register(on handle: OpaquePointer) -> Int32 {
        sqlite3_create_function_v2(
            handle,
            name,
            5,
            SQLITE_UTF8 | SQLITE_DETERMINISTIC,
            nil,
            { context, count, values in
                guard let values, count == 5,
                    let rules = HiddenFunction.text(values[0]),
                    let filter = HiddenFunction.cache.filter(for: rules),
                    let start = HiddenFunction.date(values[3]),
                    let end = HiddenFunction.date(values[4]), start <= end
                else {
                    sqlite3_result_int(context, 1)
                    return
                }
                let hides = filter.hidesScreen(
                    bundleID: HiddenFunction.text(values[1]),
                    url: HiddenFunction.text(values[2]),
                    at: start,
                    through: end
                )
                sqlite3_result_int(context, hides ? 1 : 0)
            },
            nil,
            nil,
            nil
        )
    }

    private static func date(_ value: OpaquePointer?) -> Date? {
        let type = sqlite3_value_type(value)
        guard type == SQLITE_FLOAT || type == SQLITE_INTEGER else { return nil }
        let seconds = sqlite3_value_double(value)
        return seconds.isFinite ? Date(timeIntervalSince1970: seconds) : nil
    }

    private static func text(_ value: OpaquePointer?) -> String? {
        guard let bytes = sqlite3_value_text(value) else { return nil }
        return String(cString: bytes)
    }
}

extension ShareFilter {
    func hidesScreen(bundleID: String?, url: String?, at time: Date, through end: Date? = nil)
        -> Bool
    {
        guard let bundleID, !bundleID.isEmpty else {
            return !bundleIDs.isEmpty
                || intervals.contains { $0.start <= (end ?? time) && time < $0.end }
                || hides(bundleID: "", url: url, at: time, through: end)
        }
        return hides(bundleID: bundleID, url: url, at: time, through: end)
    }
}

private final class RulesCache: @unchecked Sendable {
    private let lock = NSLock()
    private var last: (rules: String, filter: ShareFilter)?

    func filter(for rules: String) -> ShareFilter? {
        lock.withLock {
            if let last, last.rules == rules {
                return last.filter
            }
            let data = Data(rules.utf8)
            guard let filter = try? JSONDecoder().decode(ShareFilter.self, from: data) else {
                return nil
            }
            last = (rules, filter)
            return filter
        }
    }
}
