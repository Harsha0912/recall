import Foundation
import RecallCore
import RecallKit
import SQLCipher

@testable import RecallStorage

struct Clean {
    let folder: URL
    let database: RecallDatabase
    let now: Date

    init(_ folder: URL) throws {
        self.folder = folder
        database = try Perf.open(folder)
        now = try PerfHistory.newest(database)
    }

    static func saves(_ probe: PerfProbe, app: RecallDatabase, other: RecallDatabase) {
        func moment(_ app: String) -> Moment {
            Moment(
                timestamp: Date(),
                appName: "Live",
                bundleID: app,
                windowTitle: "live",
                text: "live text \(UUID())",
                source: .accessibility
            )
        }
        probe.every(50_000, "save in the app") { try app.moments.insert(moment("live")) }
        probe.every(50_000, "save from another process's connection") {
            try other.moments.insert(moment("other"))
        }
        probe.every(50_000, "search in the app") {
            _ = try app.moments.search(PerfText.words[30_000], limit: 20)
        }
    }

    func underLoad(_ name: String, _ body: () throws -> String) throws {
        let other = try Perf.open(folder)
        let probe = PerfProbe()
        Self.saves(probe, app: database, other: other)
        usleep(500_000)
        _ = PerfTrace.shared.take()
        PerfTrace.shared.start(database)
        let start = ContinuousClock.now
        let note = try body()
        let took = (ContinuousClock.now - start) / .milliseconds(1)
        PerfTrace.shared.stop(database)
        usleep(200_000)
        print(String(format: "CLEAN\t%@\t%.0f\t%@", name as NSString, took, note as NSString))
        for line in probe.finish() { print(line) }
        for entry in PerfTrace.shared.take().filter({ $0.ms >= 20 }).prefix(8) {
            Ops.show(entry, database)
        }
        print("  SEGMENTS\t\(try segments())\t\(PerfHistory.size(folder)) MB")
    }

    func segments() throws -> String {
        try Schema.searchIndexes.map { index in
            let statement = try database.database.prepare(
                "SELECT count(DISTINCT segid), count(*) FROM \(index)_idx"
            )
            guard try statement.step() else { return "" }
            return "\(index) \(statement.int(at: 0)) segments \(statement.int(at: 1)) pages"
        }.joined(separator: ", ")
    }

    func deleteRecent() throws {
        print("  SEGMENTS\t\(try segments())")
        for round in 1...2 {
            try underLoad("Delete Last 10 Minutes, number \(round)") {
                let media = MediaFolder(dataDirectory: folder)
                let report = try RecentDeleter(database: database, mediaFolder: media)
                    .deleteLast(minutes: round * 10, now: now)
                return "moments \(report.records.moments) purged \(report.records.purged)"
            }
        }
    }

    func oldest() throws -> Date {
        let statement = try database.database.prepare("SELECT min(timestamp) FROM moments")
        return try statement.step() ? statement.date(at: 0) : now
    }

    func retain() throws {
        print("  SEGMENTS\t\(try segments())")
        let days = now.timeIntervalSince(try oldest()) / 86_400
        for (name, cut) in [("a quarter day of text", 0.35), ("one more day of text", 1.35)] {
            try underLoad("cleanup, \(name)") {
                let policy = RetentionPolicy(
                    videoDays: 14,
                    audioDays: 30,
                    textDays: Int(days),
                    budgetBytes: 50_000_000_000,
                    fitsFreeSpace: true
                )
                let shift = (Double(Int(days)) - days + cut) * 86_400
                let report = try RetentionJob(
                    database: database,
                    mediaFolder: MediaFolder(dataDirectory: folder),
                    policy: policy
                ).run(now: now.addingTimeInterval(shift))
                return "text \(report.textRecords)"
            }
        }
    }

    func erasing() throws {
        print("  SEGMENTS\t\(try segments())")
        for (minutes, setting) in [(10.0, 1), (20.0, 0), (400.0, 1), (800.0, 0)] {
            let start = ContinuousClock.now
            let count = try database.inTransaction {
                for index in Schema.searchIndexes {
                    try database.database.execute(
                        "INSERT INTO \(index)(\(index), rank) VALUES ('secure-delete', \(setting))"
                    )
                }
                let from = now.addingTimeInterval(-minutes * 60)
                let count = try database.moments.delete(from: from, to: .distantFuture)
                    + database.transcripts.delete(from: from, to: .distantFuture)
                for index in Schema.searchIndexes {
                    try database.database.execute(
                        "INSERT INTO \(index)(\(index), rank) VALUES ('merge', 1)"
                    )
                    try database.database.execute(
                        "INSERT INTO \(index)(\(index), rank) VALUES ('secure-delete', 1)"
                    )
                }
                return count
            }
            let took = (ContinuousClock.now - start) / .milliseconds(1)
            print(String(format: "ERASE\tsetting %d\trecords %d\t%.0f ms", setting, count, took))
        }
    }

    func chunked(pages: Int) throws {
        print("  SEGMENTS\t\(try segments())")
        try database.inTransaction {
            _ = try database.moments.delete(from: now.addingTimeInterval(-600), to: .distantFuture)
            _ = try database.transcripts.delete(
                from: now.addingTimeInterval(-600),
                to: .distantFuture
            )
        }
        try underLoad("merge in steps of \(pages) pages") {
            var steps: [Double] = []
            for index in Schema.searchIndexes {
                var size = -pages
                while true {
                    let start = ContinuousClock.now
                    let changed = try database.database.locked {
                        let before = sqlite3_total_changes64(database.database.handle)
                        try database.database.execute(
                            "INSERT INTO \(index)(\(index), rank) VALUES ('merge', \(size))"
                        )
                        return sqlite3_total_changes64(database.database.handle) - before
                    }
                    steps.append((ContinuousClock.now - start) / .milliseconds(1))
                    if changed < 2 { break }
                    size = pages
                    usleep(2_000)
                }
            }
            steps.sort()
            return String(
                format: "steps %d median %.0f worst %.0f",
                steps.count,
                steps[steps.count / 2],
                steps[steps.count - 1]
            )
        }
    }

    func stale() throws -> (separators: Int, stale: [String]) {
        let raw = database.database
        try raw.execute(
            """
            CREATE VIRTUAL TABLE IF NOT EXISTS temp.perf_words
            USING fts5vocab('main', 'moments_fts', 'row')
            """
        )
        let live = try raw.prepare("SELECT term FROM temp.perf_words WHERE term >= ? LIMIT 1")
        let rows = try raw.prepare("SELECT CAST(term AS BLOB) FROM moments_fts_idx")
        var count = 0
        var found: [String] = []
        while try rows.step() {
            let bytes = rows.data(at: 0)
            guard bytes.count > 1 else { continue }
            count += 1
            let prefix = String(decoding: bytes.dropFirst(), as: UTF8.self)
            try live.reset()
            try live.bind(prefix, at: 1)
            let next = try live.step() ? live.string(at: 0) ?? "" : ""
            if !next.hasPrefix(prefix) { found.append(prefix) }
        }
        return (count, found)
    }

    func residue() throws {
        let start = ContinuousClock.now
        let before = try stale()
        print(
            "RESIDUE\tbefore delete\tseparators \(before.separators) stale \(before.stale.count)",
            "checked in \(ContinuousClock.now - start)"
        )
        try database.inTransaction {
            _ = try database.moments.delete(from: now.addingTimeInterval(-7_200), to: .distantFuture)
        }
        try database.database.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        let after = try stale()
        let fresh = Set(after.stale).subtracting(before.stale).sorted { $0.count > $1.count }
        print(
            "RESIDUE\tdeleted, no optimize\tseparators \(after.separators) stale \(after.stale.count)",
            "examples \(fresh.prefix(8))"
        )
        try database.purgeDeletedContent()
        let clean = try stale()
        print("RESIDUE\tafter optimize\tseparators \(clean.separators) stale \(clean.stale.count)")
        try database.inTransaction {
            _ = try database.moments.delete(
                from: now.addingTimeInterval(-14_400),
                to: .distantFuture
            )
        }
        try database.purgeDeletedContent()
        let second = try stale()
        print(
            "RESIDUE\tsecond delete and its optimize, nothing saved between",
            "\tseparators \(second.separators) stale \(second.stale.count)",
            "examples \(second.stale.prefix(8)) \(try segments())"
        )
    }
}
