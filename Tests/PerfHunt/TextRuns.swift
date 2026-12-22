import CryptoKit
import Foundation
import RecallCore
import RecallEmbeddings
import RecallScreen

@testable import RecallKit
@testable import RecallStorage

let day0 = Date(timeIntervalSince1970: 1_800_000_000)

func tables(_ database: RecallDatabase) throws -> String {
    let store = database.database
    return try store.locked {
        let statement = try store.prepare(
            "SELECT name, sum(pgsize) FROM dbstat GROUP BY name ORDER BY 2 DESC LIMIT 9"
        )
        var parts: [String] = []
        while try statement.step() {
            parts.append("\(statement.string(at: 0) ?? "?")=\(f(Double(statement.int(at: 1)) / 1e6, 2))")
        }
        return parts.joined(separator: " ")
    }
}

func pragma(_ database: RecallDatabase, _ name: String) throws -> Int {
    let store = database.database
    return try store.locked {
        let statement = try store.prepare("PRAGMA \(name)")
        return try statement.step() ? statement.int(at: 0) : -1
    }
}

enum TextRuns {
    static func text(_ scene: Scene, ticks: Int, gap: Double, every: Int = 1) throws {
        let folder = try scratch("text")
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
        let feed = Feed()
        let pipeline = CapturePipeline(
            provider: feed,
            store: database.moments,
            exclusions: .defaults,
            shortestUpdateGap: gap
        )
        var maker = ScreenMaker(scene)
        var each: [Double] = []
        var outcomes: [String: Int] = [:]
        var characters = 0
        let before = Usage.of()
        for tick in 0..<ticks {
            feed.current = maker.next(at: day0.addingTimeInterval(Double(tick) * 2))
            characters += feed.current?.text.utf8.count ?? 0
            guard tick.isMultiple(of: every) else { continue }
            let start = threadCPU()
            let outcome = try pipeline.captureOnce()
            each.append(threadCPU() - start)
            outcomes[String(String(describing: outcome).prefix { $0 != "(" }), default: 0] += 1
        }
        let after = Usage.of()
        let total = each.reduce(0, +)
        say(
            "text \(scene.rawValue) gap \(Int(gap)): ticks \(ticks) avg_chars \(characters / ticks) "
                + "cpu_ms \(spread(each)) core_pct_at_2s \(f(total / Double(ticks) / 20, 2)) "
                + "outcomes \(outcomes.sorted { $0.key < $1.key })"
        )
        say(
            "text \(scene.rawValue) gap \(Int(gap)) every \(every * 2) s: logical_MB \(f(after.logicalWrites - before.logicalWrites)) "
                + "disk_MB \(f(after.diskWrites - before.diskWrites)) "
                + "db_MB \(f(Double(try database.databaseBytes().text) / 1e6, 2)) "
                + "hours \(f(Double(ticks) / 1_800, 2)) sync \(try pragma(database, "synchronous")) "
                + "cache \(try pragma(database, "cache_size")) footprint \(f(after.footprint))"
        )
        say("tables \(try tables(database))")
        say("check \(scene.rawValue) \(try check(database))")
    }

    static func check(_ database: RecallDatabase) throws -> String {
        let store = database.database
        try store.locked {
            try store.execute("INSERT INTO moments_fts(moments_fts, rank) VALUES ('integrity-check', 1)")
        }
        var lines: [String] = []
        for query in ["budget", "meeting", "karlo", "token", "velmi", "invoice design", "tra*", "zolen marit"] {
            for hit in try database.moments.search(query, limit: 500) {
                lines.append("\(query)|\(hit.moment.timestamp.timeIntervalSince1970)|\(hit.snippet)")
            }
        }
        for moment in try database.moments.moments(from: .distantPast, to: .distantFuture) {
            lines.append("\(moment.timestamp.timeIntervalSince1970)|\(moment.windowTitle)|\(moment.text)")
        }
        let digest = SHA256.hash(data: Data(lines.joined(separator: "\n").utf8)).prefix(6)
            .map { String(format: "%02x", $0) }.joined()
        return "index intact, \(lines.count) results and moments, digest \(digest)"
    }

    static func parts(_ scene: Scene, rounds: Int) {
        var maker = ScreenMaker(scene)
        let shots = (0..<rounds).map { maker.next(at: day0.addingTimeInterval(Double($0) * 2)) }
        let redactor = Redactor()
        func time(_ name: String, _ body: (Int) -> Void) {
            var each: [Double] = []
            for index in 0..<rounds {
                let start = threadCPU()
                body(index)
                each.append(threadCPU() - start)
            }
            say("part \(scene.rawValue) \(name): ms \(spread(each, 3))")
        }
        time("fingerprint") { _ = ChangeDetector.fingerprint(of: shots[$0]) }
        time("redact_once") { _ = redactor.redact(shots[$0].text) }
        time("redact_escapes") { _ = redactor.redactEscapes(redacted: shots[$0].text) }
        time("merge_kind") {
            guard $0 > 0 else { return }
            _ = MomentMerge.kind(
                lastSaved: shots[$0 - 1],
                lastSavedAt: shots[$0 - 1].capturedAt,
                next: shots[$0]
            )
        }
        for rule in RedactionRule.builtIn {
            let single = Redactor(rules: [rule])
            var each: [Double] = []
            for index in 0..<min(rounds, 12) {
                let start = threadCPU()
                _ = single.redact(shots[index].text)
                each.append(threadCPU() - start)
            }
            let mean = each.reduce(0, +) / Double(each.count)
            if mean > 0.05 { say("rule \(scene.rawValue) \(f(mean, 3)) ms \(rule.name)") }
        }
    }

    static func loop(_ scene: Scene, seconds: Double) throws {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { try text(scene, ticks: 300, gap: 30) }
    }

    static func day(hours: Int, engine name: String) async throws {
        let folder = try scratch("day")
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
        let feed = Feed()
        let pipeline = CapturePipeline(
            provider: feed,
            store: database.moments,
            exclusions: .defaults,
            shortestUpdateGap: 30
        )
        let worker = name == "worker" ? try workerEngine() : nil
        let engine: any EmbeddingEngine = worker ?? HashEngine()
        let indexer = EmbeddingIndexer(database: database, engine: engine, battery: .never)
        var capture = 0.0
        var index = 0.0
        var serial = 0
        let begin = Usage.of()
        var last = begin
        for hour in 0..<hours {
            for block in 0..<12 {
                let scene = Scene.allCases[(hour * 12 + block) % Scene.allCases.count]
                serial += 1
                var maker = ScreenMaker(scene, serial: serial % 40)
                for tick in 0..<150 {
                    let at = day0.addingTimeInterval(Double(hour * 3_600 + block * 300 + tick * 2))
                    feed.current = maker.next(at: at)
                    let start = threadCPU()
                    _ = try pipeline.captureOnce()
                    capture += threadCPU() - start
                }
                let start = Usage.of().cpu
                let end = day0.addingTimeInterval(Double(hour * 3_600 + (block + 1) * 300 + 61))
                _ = try await indexer.indexAll(now: { end })
                index += Usage.of().cpu - start
            }
            let now = Usage.of()
            let sizes = try database.databaseBytes()
            var line =
                "day \(name) hour \(hour + 1): footprint \(f(now.footprint)) capture_cpu_s \(f(capture / 1_000)) "
                + "index_cpu_s \(f(index)) logical_MB \(f(now.logicalWrites - last.logicalWrites)) "
                + "disk_MB \(f(now.diskWrites - last.diskWrites)) text_MB \(f(Double(sizes.text) / 1e6, 2)) "
                + "vectors_MB \(f(Double(sizes.vectors) / 1e6, 2)) moments \(try database.moments.count())"
            if let pid = await worker?.workerProcessIdentifier {
                let used = Usage.of(pid)
                line += " worker_cpu_s \(f(used.cpu)) worker_MB \(f(used.footprint)) worker_peak_MB \(f(used.lifetimePeak))"
            }
            say(line)
            capture = 0
            index = 0
            last = now
        }
        say("tables \(try tables(database))")
        if let pid = await worker?.workerProcessIdentifier {
            try await Task.sleep(for: .seconds(20))
            let idle = Usage.of(pid)
            try await Task.sleep(for: .seconds(20))
            let later = Usage.of(pid)
            say("worker idle: MB \(f(later.footprint)) cpu_ms_in_20s \(f((later.cpu - idle.cpu) * 1_000))")
            await worker?.stop()
        }
    }

    static func workerEngine() throws -> WorkerEmbeddingEngine {
        guard let binary = EmbeddingWorkerLaunch.recallBeside() else {
            throw CocoaError(.fileNoSuchFile)
        }
        let tier: HardwareTier =
            ProcessInfo.processInfo.environment["PERF_TIER"] == "light" ? .light : .heavy
        return WorkerEmbeddingEngine(
            model: EmbeddingModel.forTier(tier),
            launch: .recallIndexWorker(executable: binary, tier: tier)
        )
    }
}

struct HashEngine: EmbeddingEngine {
    let modelID = "perf-384"
    let dimensions = 384
    let maxCharacters = 1_200
    func prepare() async throws {}
    func embed(_ texts: [String], as purpose: EmbeddingPurpose) async throws -> [[Float]] {
        texts.map { text in
            var random = Seeded(state: UInt64(bitPattern: Int64(text.utf8.reduce(7) { $0 &* 31 &+ Int($1) })))
            return (0..<384).map { _ in Float(random.next() % 1_000) / 1_000 }
        }
    }
}
