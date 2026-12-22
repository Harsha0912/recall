import Foundation

struct SearchIndexRewrite {
    static let pagesPerStep = 250

    let database: Database
    let index: String
    var pages = pagesPerStep

    func run(afterStep: (Duration) throws -> Void) throws {
        var waiting = try step { () -> Set<Int64> in
            try preferSmallMerges()
            let old = try segments()
            guard !old.isEmpty else { return [] }
            try startMergingEverySegment()
            return try segments().intersection(old)
        }
        try afterStep(waiting.took)
        while !waiting.value.isEmpty {
            let left = waiting.value
            waiting = try step {
                let before = database.totalChanges
                try merge(pages)
                if database.totalChanges - before < 2 { try startMergingEverySegment() }
                return try segments().intersection(left)
            }
            try afterStep(waiting.took)
        }
    }

    static func letOthersIn(after took: Duration) {
        let seconds = took / .seconds(1)
        Thread.sleep(forTimeInterval: min(max(seconds / 2, 0.005), 0.1))
    }

    func segments() throws -> Set<Int64> {
        let next = try database.prepare(
            "SELECT id FROM \(index)_data WHERE id >= ? ORDER BY id LIMIT 1"
        )
        var found: Set<Int64> = []
        var segment: Int64 = 1
        while true {
            try next.reset()
            try next.bind(segment << Self.segmentShift, at: 1)
            guard try next.step() else { return found }
            segment = next.int64(at: 0) >> Self.segmentShift
            found.insert(segment)
            segment += 1
        }
    }

    private static let segmentShift: Int64 = 37
    private static let placeholder: Int64 = -1

    private func step<Value>(_ body: () throws -> Value) throws -> (value: Value, took: Duration) {
        let start = ContinuousClock.now
        let value = try database.inTransaction(body)
        return (value, ContinuousClock.now - start)
    }

    private func merge(_ pages: Int) throws {
        try database.execute("INSERT INTO \(index)(\(index), rank) VALUES ('merge', \(pages))")
    }

    private func startMergingEverySegment() throws {
        try database.execute(
            "INSERT INTO \(index)(rowid, text) VALUES (\(Self.placeholder), 'a')"
        )
        try database.execute(
            """
            INSERT INTO \(index)(\(index), rowid, text)
            VALUES ('delete', \(Self.placeholder), 'a')
            """
        )
        try merge(-pages)
    }

    private func preferSmallMerges() throws {
        let setting = try database.prepare("SELECT v FROM \(index)_config WHERE k = 'usermerge'")
        if try setting.step(), setting.int(at: 0) == 2 { return }
        try database.execute("INSERT INTO \(index)(\(index), rank) VALUES ('usermerge', 2)")
    }
}
