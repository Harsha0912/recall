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
        let shown = try HiddenFunction.shownSQL(hidden, table: "m.")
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
            video: VideoStore(database: database, hidden: filter)
        )
    }
}

enum HiddenFunction {
    static let name = "recall_hides"

    private static let cache = RulesCache()

    static func shownSQL(_ filter: ShareFilter, table: String) throws -> String {
        guard !filter.isEmpty else { return "1" }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let rules = String(decoding: try encoder.encode(filter), as: UTF8.self)
        let quoted = rules.replacingOccurrences(of: "'", with: "''")
        return "NOT \(name)('\(quoted)', \(table)bundle_id, \(table)url)"
    }

    static func register(on handle: OpaquePointer) -> Int32 {
        sqlite3_create_function_v2(
            handle,
            name,
            3,
            SQLITE_UTF8 | SQLITE_DETERMINISTIC,
            nil,
            { context, count, values in
                guard let values, count == 3 else { return }
                let hides = HiddenFunction.hides(
                    rules: HiddenFunction.text(values[0]) ?? "",
                    bundleID: HiddenFunction.text(values[1]) ?? "",
                    url: HiddenFunction.text(values[2])
                )
                sqlite3_result_int(context, hides ? 1 : 0)
            },
            nil,
            nil,
            nil
        )
    }

    static func hides(rules: String, bundleID: String, url: String?) -> Bool {
        guard let filter = cache.filter(for: rules) else { return true }
        return filter.hides(bundleID: bundleID, url: url)
    }

    private static func text(_ value: OpaquePointer?) -> String? {
        guard let bytes = sqlite3_value_text(value) else { return nil }
        return String(cString: bytes)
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
