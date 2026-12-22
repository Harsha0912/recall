import Foundation
import SQLCipher

@testable import RecallStorage

struct Opens {
    let ops: Ops
    var database: RecallDatabase { ops.database }

    init(_ folder: URL) throws { ops = try Ops(folder) }

    private var connections: [(String, Database)] {
        [("writer", database.database)]
            + PerfReaders.idle(database).enumerated().map { ("reader\($0.offset)", $0.element) }
    }

    private func pages(_ connection: Database, reset: Bool) -> [Int32] {
        [SQLITE_DBSTATUS_CACHE_HIT, SQLITE_DBSTATUS_CACHE_MISS, SQLITE_DBSTATUS_CACHE_USED].map {
            var current: Int32 = 0
            var highest: Int32 = 0
            sqlite3_db_status(connection.handle, $0, &current, &highest, reset ? 1 : 0)
            return current
        }
    }

    private func open(_ label: String, _ body: Ops.Body, times: Int = 4) async throws -> Double {
        for (_, connection) in connections { _ = pages(connection, reset: true) }
        var took: [Double] = []
        for _ in 0..<times { took.append(try await Ops.ms(body).0) }
        let used = connections.map { name, connection in
            let count = pages(connection, reset: true)
            return "\(name) hit \(count[0]) miss \(count[1]) kb \(count[2] / 1_024)"
        }
        let list = took.map { String(format: "%.0f", $0) }.joined(separator: " ")
        print("OPEN\t\(label)\t\(list)\t\(used.joined(separator: "; "))")
        return took.sorted()[times / 2]
    }

    func scans() async throws {
        let list = try ops.list()
        let name = "meaning only"
        let scan = list.first { $0.0 == name }!.1
        func look(_ label: String) async throws {
            _ = try await open(label, scan)
            try await ops.sample(
                name,
                into: ops.folder.appendingPathComponent("\(label).txt").path
            )
        }
        try await look("reader")
        for (_, connection) in connections {
            for setting in ["cache_size", "mmap_size", "synchronous", "locking_mode", "read_uncommitted"] {
                let statement = try connection.prepare("PRAGMA \(setting)")
                if try statement.step() {
                    print("SETTING\t\(setting)\t\(statement.string(at: 0))")
                }
            }
        }
        PerfReaders.drop(database)
        try await look("writer")
        let again = try ops.list().first { $0.0 == name }!.1
        _ = try await open("writer again", again)
    }

    func run() async throws {
        let list = try ops.list()
        func body(_ name: String) -> Ops.Body { list.first { $0.0 == name }!.1 }
        let newest = body("open result, newest")
        _ = try await open("before any search", newest)
        for name in ["2 letters, hybrid", "rare word, hybrid", "no match, hybrid"] {
            var took: [String] = []
            for _ in 0..<4 {
                took.append(String(format: "%.0f", try await Ops.ms(body("type " + name)).0))
            }
            print("TYPE\t\(name)\t\(took.joined(separator: " "))")
        }
        let after = try await open("after searches", newest)
        guard after > 1_000 else { return }
        print("SLOW")
        try await ops.sample(
            "open result, newest",
            into: ops.folder.appendingPathComponent("slow.txt").path
        )
        _ = try await open("again", newest)
        for (_, connection) in connections.dropFirst() {
            sqlite3_db_release_memory(connection.handle)
        }
        _ = try await open("readers' memory released", newest)
        sqlite3_db_release_memory(database.database.handle)
        _ = try await open("writer's memory released", newest)
        for (_, connection) in connections { try connection.execute("PRAGMA cache_size = -16384") }
        _ = try await open("16 MB cache each", newest)
        PerfReaders.drop(database)
        _ = try await open("writer only", newest)
    }
}
