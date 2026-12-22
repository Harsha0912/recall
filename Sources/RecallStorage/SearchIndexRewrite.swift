import Foundation

struct SearchIndexRewrite {
    static let pagesPerStep = 100

    let database: Database
    let index: String
    var pages = pagesPerStep

    func run(afterStep: (Duration) throws -> Void) throws {
        var left = try step(startRewriting)
        try afterStep(left.took)
        while !left.old.isEmpty {
            let old = left.old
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

    private func startRewriting() throws -> Set<Int64> {
        try preferSmallMerges()
        guard let old = try? structure().segments else {
            try rewriteAtOnce()
            return []
        }
        guard !old.isEmpty else { return [] }
        try addEmptySegment()
        try merge(-pages)
        let now = try structure()
        guard now.segments.intersection(old).isSubset(of: now.beingMerged) else {
            try rewriteAtOnce()
            return []
        }
        return now.beingMerged.intersection(old)
    }

    private func keepRewriting(_ old: Set<Int64>) throws -> Set<Int64> {
        let before = database.totalChanges
        try merge(pages)
        let left = try structure().beingMerged.intersection(old)
        guard left.isEmpty || database.totalChanges - before >= 2 else {
            try rewriteAtOnce()
            return []
        }
        return left
    }

    private func step(_ body: () throws -> Set<Int64>) throws -> (old: Set<Int64>, took: Duration) {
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
