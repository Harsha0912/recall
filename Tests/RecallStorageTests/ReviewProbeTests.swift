import Foundation
import RecallCore
import Testing

@testable import RecallStorage

private struct Capped: Error {}
private func note(_ text: String) { print("error: \(text)") }
private let begin = 1_800_000_000.0
private let stem = "zqvorbexlumnaticploxtravendiquor"

private func at(_ seconds: Double) -> Date { Date(timeIntervalSince1970: begin + seconds) }

private func filler(_ index: Int) -> String {
    (0..<150).map { "word\((index * 7_919 + $0 * 104_729) % 90_000)" }.joined(separator: " ")
        + " kept\(index)"
}

private func indexWords(_ database: RecallDatabase) throws -> Set<String> {
    let entry = try database.database.prepare("SELECT CAST(term AS BLOB) FROM moments_fts_idx")
    var found: Set<String> = []
    while try entry.step() {
        found.insert(String(decoding: entry.data(at: 0).dropFirst(), as: UTF8.self))
    }
    return found
}

private func vocabulary(_ database: RecallDatabase) throws -> Set<String> {
    try database.database.execute(
        "CREATE VIRTUAL TABLE IF NOT EXISTS temp.words USING fts5vocab('main', 'moments_fts', 'row')"
    )
    let entry = try database.database.prepare("SELECT term FROM temp.words")
    var found: Set<String> = []
    while try entry.step() { found.insert(entry.string(at: 0) ?? "") }
    return found
}

@Test func reviewProbeRoundsWhileSaving() throws {
    var lines: [String] = []
    for single in [false, true] {
        for pages in [20, 60] {
            for every in [0, 1, 2, 3, 5] {
                let folder = try makeTemporaryFolder("review-rounds")
                defer { try? FileManager.default.removeItem(at: folder) }
                let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
                for index in 0..<400 {
                    try database.moments.insert(makeMoment(filler(index), at: begin + Double(index)))
                }
                let rewrite = SearchIndexRewrite(
                    database: database.database, index: "moments_fts", pages: pages
                )
                if single {
                    try rewrite.run { _ in }
                    try database.moments.insert(makeMoment("extra", at: begin + 5_000))
                }
                let old = try rewrite.segments()
                var steps = 0
                var capped = false
                do {
                    try rewrite.run { _ in
                        steps += 1
                        if steps >= 1_500 { throw Capped() }
                        if every > 0, steps % every == 0 {
                            try database.moments.insert(
                                makeMoment("during \(steps)", at: begin + 10_000 + Double(steps))
                            )
                        }
                    }
                } catch is Capped { capped = true }
                lines.append("every\(every) old\(old.count) steps\(steps)\(capped ? "CAP" : "")")
            }
            note("REPORT rounds single=\(single) pages=\(pages): \(lines.joined(separator: "; "))")
            lines = []
        }
    }
}

@Test func reviewProbeMarkThatCannotBeReplaced() throws {
    let folder = try makeTemporaryFolder("review-mark")
    let keyStore = InMemoryKeyStore()
    let database = try RecallDatabase.open(in: folder, keyStore: keyStore)
    let reader = try RecallDatabase.open(in: folder, keyStore: keyStore)
    func words(_ last: ClosedRange<Int>) -> [String] {
        (1_000..<3_000).flatMap { number in last.map { "\(stem)\(number)\($0)" } }
    }
    try database.moments.insert(makeMoment(words(0...0).joined(separator: " "), at: begin))
    let secret = words(1...9)
    try database.moments.insert(makeMoment(secret.joined(separator: " "), at: begin + 90_000))
    try database.moments.insert(makeMoment("early", at: begin + 50_000))
    database.database.setBusyTimeout(milliseconds: 0)
    try reader.database.execute("BEGIN")
    do {
        let read = try reader.database.prepare("SELECT count(*) FROM moments")
        _ = try read.step()
        let first = try database.deleteRecords(from: at(49_999), to: at(50_001))
        #expect(!first.purged)
    }
    try reader.database.execute("COMMIT")
    let mark = String(decoding: try Data(contentsOf: database.purgeMarker), as: UTF8.self)
    try FileManager.default.setAttributes(
        [.immutable: true], ofItemAtPath: database.purgeMarker.path
    )
    let report = try database.deleteRecords(from: at(89_000), to: .distantFuture)
    try FileManager.default.setAttributes(
        [.immutable: false], ofItemAtPath: database.purgeMarker.path
    )
    let left = try indexWords(database).intersection(secret)
    let scanner = PageScanner(key: try #require(try keyStore.readKey()))
    let pages = try left.first.map {
        try scanner.pagesContaining(
            $0, databaseURL: folder.appendingPathComponent(RecallDatabase.fileName)
        ).database
    }
    note(
        "REPORT mark journal=\(mark.hasPrefix("journal ")) moments=\(report.moments) purged=\(report.purged) deletedWordsLeft=\(left.count) pagesWithOne=\(pages ?? 0)"
    )
}

@Test func reviewProbeRowsOfAnUnknownSegment() throws {
    let folder = try makeTemporaryFolder("review-orphan")
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    for index in 0..<20 {
        try database.moments.insert(makeMoment(filler(index), at: begin + Double(index)))
    }
    try database.database.execute(
        "INSERT INTO moments_fts_data(id, block) VALUES ((1500 << 37) + 1, x'00000004')"
    )
    try database.database.execute("INSERT INTO moments_fts(moments_fts) VALUES ('optimize')")
    var steps = 0
    var capped = false
    do {
        _ = try database.purgeText { _ in
            steps += 1
            if steps >= 500 { throw Capped() }
        }
    } catch is Capped { capped = true }
    note("REPORT orphan steps=\(steps) capped=\(capped) optimizeAccepted=true")
}

private struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private final class Fuzz {
    let connections: [RecallDatabase]
    var dice: Dice
    var live: [Int: Set<String>] = [:]
    var gone: Set<String> = []
    var next = 0
    var depth = 0
    var steps = 0
    var purges = 0
    var leaks: [String] = []

    init(folder: URL, seed: UInt64) throws {
        let keys = InMemoryKeyStore()
        connections = [
            try RecallDatabase.open(in: folder, keyStore: keys),
            try RecallDatabase.open(in: folder, keyStore: keys),
        ]
        dice = Dice(state: seed)
    }

    func insert() throws {
        next += 1
        let count = Int.random(in: 1...400, using: &dice)
        let words = (0..<count).map { _ in
            "\(stem)\(Int.random(in: 0..<10_000, using: &dice))n\(next)x"
        }
        live[next] = Set(words)
        try connections.randomElement(using: &dice)!.moments.insert(
            makeMoment(words.joined(separator: " "), at: begin + Double(next) * 60)
        )
    }

    func delete() throws {
        guard let id = live.keys.sorted().randomElement(using: &dice) else { return }
        let database = connections.randomElement(using: &dice)!
        let count = try database.inTransaction {
            let count = try database.moments.delete(
                from: at(Double(id) * 60 - 1), to: at(Double(id) * 60 + 1)
            )
            database.markPurgePending()
            return count
        }
        #expect(count == 1)
        gone.formUnion(live.removeValue(forKey: id)!)
    }

    func purge() throws {
        depth += 1
        defer { depth -= 1 }
        let before = gone
        let database = connections.randomElement(using: &dice)!
        let pages = Int.random(in: 1...12, using: &dice)
        let done = try database.purgeText(pages: pages) { _ in
            self.steps += 1
            if self.steps > 60_000 { throw Capped() }
            switch Int.random(in: 0..<20, using: &self.dice) {
            case 0..<7: try self.insert()
            case 7..<9: try self.delete()
            case 9 where self.depth < 3: try self.purge()
            default: break
            }
        }
        purges += 1
        guard done else { return }
        let left = try indexWords(database).union(vocabulary(database)).intersection(before)
        if !left.isEmpty { leaks.append("\(left.count) words after purge \(purges)") }
        if !connections[0].hasPendingPurge {
            let newer = try indexWords(database).union(vocabulary(database)).intersection(gone)
            if !newer.isEmpty { leaks.append("not pending but \(newer.count) words left") }
        }
    }
}

@Test(arguments: 1...12)
func reviewProbeRandomOrder(seed: Int) throws {
    let folder = try makeTemporaryFolder("review-fuzz")
    defer { try? FileManager.default.removeItem(at: folder) }
    let fuzz = try Fuzz(folder: folder, seed: UInt64(seed))
    var capped = false
    do {
        for _ in 0..<15 { try fuzz.insert() }
        for _ in 0..<12 {
            for _ in 0..<4 { try fuzz.insert() }
            try fuzz.delete()
            try fuzz.purge()
        }
    } catch is Capped { capped = true }
    var tries = 0
    while fuzz.connections[0].hasPendingPurge, tries < 5 {
        tries += 1
        _ = try fuzz.connections[1].finishPendingPurge()
    }
    let database = fuzz.connections[0]
    let kept = fuzz.live.values.reduce(into: Set<String>()) { $0.formUnion($1) }
    let others: Set<String> = ["notes", "untitled"]
    let extra = try vocabulary(database).subtracting(kept).subtracting(others)
    let missing = kept.subtracting(try vocabulary(database))
    try database.database.execute(
        "INSERT INTO moments_fts(moments_fts, rank) VALUES ('integrity-check', 1)"
    )
    if !fuzz.leaks.isEmpty || !extra.isEmpty || !missing.isEmpty || capped || tries == 5 {
        note(
            "BROKEN seed=\(seed) leaks=\(fuzz.leaks.prefix(3)) extra=\(extra.count) missing=\(missing.count) capped=\(capped) tries=\(tries)"
        )
    }
    if seed == 1 { note("REPORT fuzz purges=\(fuzz.purges) steps=\(fuzz.steps) rows=\(fuzz.next)") }
}

@Test func reviewProbeTwoPurgersAndASaver() throws {
    let folder = try makeTemporaryFolder("review-threads")
    let keys = InMemoryKeyStore()
    let app = try RecallDatabase.open(in: folder, keyStore: keys)
    let tool = try RecallDatabase.open(in: folder, keyStore: keys)
    for index in 0..<3_000 {
        try app.moments.insert(makeMoment(filler(index), at: begin + Double(index)))
    }
    func seconds(_ body: () throws -> Void) rethrows -> Double {
        let clock = ContinuousClock.now
        try body()
        return (ContinuousClock.now - clock) / .seconds(1)
    }
    let alone = try seconds { _ = try app.purgeDeletedContent() }
    nonisolated(unsafe) var stop = false
    nonisolated(unsafe) var saved = 0
    nonisolated(unsafe) var slowest = 0.0
    nonisolated(unsafe) var failures = 0
    let saverDone = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
        while !stop {
            let clock = ContinuousClock.now
            do {
                try tool.moments.insert(makeMoment("live \(saved)", at: begin + 100_000 + Double(saved)))
                saved += 1
            } catch { failures += 1 }
            slowest = max(slowest, (ContinuousClock.now - clock) / .seconds(1))
            usleep(50_000)
        }
        saverDone.signal()
    }
    let saving = try seconds { _ = try app.purgeDeletedContent() }
    nonisolated(unsafe) var second = "none"
    let toolDone = DispatchSemaphore(value: 0)
    let both = try seconds {
        app.markPurgePending()
        Thread.detachNewThread {
            second = (try? tool.purgeDeletedContent()).map { "\($0)" } ?? "threw"
            toolDone.signal()
        }
        let first = (try? app.purgeDeletedContent()).map { "\($0)" } ?? "threw"
        toolDone.wait()
        second += "/\(first)"
    }
    stop = true
    saverDone.wait()
    note(
        "REPORT threads alone=\(alone) saving=\(saving) both=\(both) results=\(second) saved=\(saved) slowestSave=\(slowest) failures=\(failures)"
    )
}

@Test func reviewProbeFullDisk() throws {
    let folder = try makeTemporaryFolder("review-full")
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    for index in 0..<400 {
        try database.moments.insert(makeMoment(filler(index), at: begin + Double(index)))
    }
    try database.moments.insert(makeMoment("\(stem)1 secret", at: begin + 90_000))
    try database.inTransaction {
        _ = try database.moments.delete(from: at(89_000), to: .distantFuture)
        database.markPurgePending()
    }
    let count = try database.database.prepare("PRAGMA page_count")
    _ = try count.step()
    let pages = count.int(at: 0)
    try count.reset()
    try database.database.execute("PRAGMA max_page_count = \(pages)")
    var steps = 0
    var result = "finished"
    do { _ = try database.purgeText(pages: 20) { _ in steps += 1 } } catch { result = "\(error)" }
    let pending = database.hasPendingPurge
    try database.database.execute("PRAGMA max_page_count = 1000000")
    let kept = try database.moments.search("kept7").count
    let later = try database.finishPendingPurge()
    try database.database.execute(
        "INSERT INTO moments_fts(moments_fts, rank) VALUES ('integrity-check', 1)"
    )
    note("REPORT full result=\(result) steps=\(steps) pending=\(pending) kept=\(kept) later=\(later) stillPending=\(database.hasPendingPurge)")
}
