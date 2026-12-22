import Foundation

struct SearchIndexRewrite {
    static let pagesPerStep = 100

    let database: Database
    let index: String
    var pages = pagesPerStep

    func run(afterStep: (Duration) throws -> Void) throws {
        var left = try step(startRewriting)
        try afterStep(left.took)
        while let old = left.old {
            left = try step { try keepRewriting(old) }
            try afterStep(left.took)
        }
    }

    static func letOthersIn(after took: Duration) {
        Thread.sleep(forTimeInterval: min(max(took / .seconds(1) / 3, 0.002), 0.05))
    }

    func structure() throws -> SearchIndexStructure {
        let record = try database.prepare("SELECT block FROM \(index)_data WHERE id = 10")
        guard try record.step() else { throw SearchIndexStructure.unreadable }
        return try SearchIndexStructure(record: record.data(at: 0))
    }

    private static let placeholder: Int64 = -1

    private func startRewriting() throws -> [Int64]? {
        try preferSmallMerges()
        try addEmptySegment()
        try merge(-pages)
        guard let now = try? structure() else {
            try rewriteAtOnce()
            return nil
        }
        let merging = now.merges.flatMap { $0 }
        guard now.merges.count <= 1, now.segments.count == merging.count + 1 else {
            try rewriteAtOnce()
            return nil
        }
        return now.merges.first
    }

    private func keepRewriting(_ old: [Int64]) throws -> [Int64]? {
        let before = database.totalChanges
        try merge(pages)
        guard try structure().merges.contains(old) else { return nil }
        guard database.totalChanges - before >= 2 else {
            try rewriteAtOnce()
            return nil
        }
        return old
    }

    private func step(_ body: () throws -> [Int64]?) throws -> (old: [Int64]?, took: Duration) {
        let start = ContinuousClock.now
        let old = try database.inTransaction(body)
        return (old, ContinuousClock.now - start)
    }

    private func merge(_ pages: Int) throws {
        try database.execute("INSERT INTO \(index)(\(index), rank) VALUES ('merge', \(pages))")
    }

    private func rewriteAtOnce() throws {
        try addEmptySegment()
        try database.execute("INSERT INTO \(index)(\(index)) VALUES ('optimize')")
    }

    private func addEmptySegment() throws {
        try database.execute(
            "INSERT INTO \(index)(rowid, text) VALUES (\(Self.placeholder), 'a')"
        )
        try database.execute(
            """
            INSERT INTO \(index)(\(index), rowid, text)
            VALUES ('delete', \(Self.placeholder), 'a')
            """
        )
    }

    private func preferSmallMerges() throws {
        let setting = try database.prepare("SELECT v FROM \(index)_config WHERE k = 'usermerge'")
        if try setting.step(), setting.int(at: 0) == 2 { return }
        try database.execute("INSERT INTO \(index)(\(index), rank) VALUES ('usermerge', 2)")
    }
}

extension RecallDatabase {
    func erasingInRewrite<Result>(_ body: () throws -> Result) throws -> Result {
        for index in Schema.searchIndexes { try setErasing(false, in: index) }
        let result = try body()
        for index in Schema.searchIndexes {
            try database.execute("INSERT INTO \(index)(\(index), rank) VALUES ('merge', 1)")
            try setErasing(true, in: index)
        }
        return result
    }

    private func setErasing(_ on: Bool, in index: String) throws {
        try database.execute(
            "INSERT INTO \(index)(\(index), rank) VALUES ('secure-delete', \(on ? 1 : 0))"
        )
    }
}
