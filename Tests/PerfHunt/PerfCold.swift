import Foundation
import RecallCore

@testable import RecallStorage

enum Cold {
    static func plain(_ folder: URL) throws -> (ms: Double, open: Double, rows: Int, bytes: Int) {
        let start = ContinuousClock.now
        let database = try Perf.open(folder).database
        let opened = ContinuousClock.now
        var after: Int64 = 0
        var rows = 0
        var bytes = 0
        var more = true
        while more {
            more = try database.locked {
                let statement = try database.prepare(
                    "SELECT id, vector FROM embedding_vectors WHERE id > ?1 ORDER BY id LIMIT 4096"
                )
                try statement.bind(after, at: 1)
                var page = 0
                while try statement.step() {
                    after = statement.int64(at: 0)
                    statement.withBytes(at: 1) { bytes += $0.count }
                    page += 1
                }
                rows += page
                return page == 4_096
            }
        }
        return (
            (ContinuousClock.now - opened) / .milliseconds(1), (opened - start) / .milliseconds(1),
            rows, bytes
        )
    }

    final class Next: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func take() -> Int {
            lock.withLock {
                value += 1
                return value - 1
            }
        }
    }

    static func ahead(_ folder: URL, helpers: Int, block: Int64) throws -> DispatchGroup {
        let group = DispatchGroup()
        let next = Next()
        for _ in 0..<helpers {
            let thread = Thread {
                defer { group.leave() }
                guard let database = try? Perf.open(folder).database,
                    let last = try? database.locked({ () throws -> Int64 in
                        let statement = try database.prepare(
                            "SELECT max(id) FROM embedding_vectors"
                        )
                        return try statement.step() ? statement.int64(at: 0) : 0
                    })
                else { return print("HELPER FAILED") }
                while true {
                    let start = Int64(next.take()) * block
                    guard start < last else { return }
                    try? database.locked {
                        let statement = try database.prepare(
                            "SELECT sum(length(vector)) FROM embedding_vectors WHERE id > ?1 AND id <= ?2"
                        )
                        try statement.bind(start, at: 1)
                        try statement.bind(start + block, at: 2)
                        _ = try statement.step()
                    }
                }
            }
            thread.stackSize = 4 << 20
            group.enter()
            thread.start()
        }
        return group
    }

    static func cpu() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) * 1_000
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000
    }

    static func run(_ folder: URL, _ how: String) throws {
        let begin = ContinuousClock.now
        let parts = how.split(separator: "-").map(String.init)
        var group: DispatchGroup?
        if parts[0] == "ahead" {
            group = try ahead(folder, helpers: Int(parts[1])!, block: Int64(parts[2])!)
        }
        if parts[0] == "file" {
            let cat = Process()
            cat.executableURL = URL(fileURLWithPath: "/bin/dd")
            cat.arguments = [
                "if=" + folder.appendingPathComponent("recall.db").path, "of=/dev/null", "bs=1m",
            ]
            cat.standardError = FileHandle.nullDevice
            try cat.run()
            if parts[1] == "first" { cat.waitUntilExit() }
        }
        let before = (ContinuousClock.now - begin) / .milliseconds(1)
        let found = try plain(folder)
        let total = (ContinuousClock.now - begin) / .milliseconds(1)
        group?.wait()
        print(
            String(
                format: "COLD\t%@\ttotal %.0f\tscan %.0f\topen %.0f\tbefore %.0f\tcpu %.0f\trows %d\tMB %.0f",
                how as NSString, total, found.ms, found.open, before, cpu(), found.rows,
                Double(found.bytes) / 1_048_576
            )
        )
    }
}
