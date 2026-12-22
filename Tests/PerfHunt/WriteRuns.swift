import Foundation
import RecallCore
import RecallEmbeddings
import RecallScreen

@testable import RecallKit
@testable import RecallStorage

enum WriteRuns {
    static func captured(_ scene: Scene, setup: [String], gap: Double, name: String) throws {
        let folder = try scratch("writes")
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
        for line in setup { try database.database.locked { try database.database.execute(line) } }
        let feed = Feed()
        let pipeline = CapturePipeline(
            provider: feed, store: database.moments, exclusions: .defaults, shortestUpdateGap: gap
        )
        var maker = ScreenMaker(scene)
        var writes = 0
        var perWrite: [Double] = []
        let before = Usage.of()
        for tick in 0..<1_800 {
            feed.current = maker.next(at: day0.addingTimeInterval(Double(tick) * 2))
            let start = Usage.of().logicalWrites
            switch try pipeline.captureOnce() {
            case .saved, .updated:
                writes += 1
                perWrite.append((Usage.of().logicalWrites - start) * 1_000)
            default: break
            }
        }
        let after = Usage.of()
        say(
            "writes \(scene.rawValue) \(name): saves \(writes) logical_MB \(f(after.logicalWrites - before.logicalWrites)) "
                + "disk_MB \(f(after.diskWrites - before.diskWrites)) kB_per_save \(spread(perWrite, 0)) "
                + "kept_MB \(f(Double(try database.databaseBytes().text) / 1e6, 2)) cpu_s \(f(after.cpu - before.cpu))"
        )
    }

    static func all() throws {
        let cases: [(String, [String])] = [
            ("shipped", []),
            ("checkpoint_1000", ["PRAGMA wal_autocheckpoint = 1000", "PRAGMA journal_size_limit = 4194304"]),
            ("fts_automerge_0", ["INSERT INTO moments_fts(moments_fts, rank) VALUES ('automerge', 0)"]),
            ("fts_no_secure", ["INSERT INTO moments_fts(moments_fts, rank) VALUES ('secure-delete', 0)"]),
        ]
        for scene in Scene.allCases {
            for (name, setup) in cases { try captured(scene, setup: setup, gap: 30, name: name) }
            try captured(scene, setup: [], gap: 58, name: "gap_58")
        }
    }

    static func reload() async throws {
        let worker = try TextRuns.workerEngine()
        let engine: any EmbeddingEngine = worker
        try await engine.prepare()
        var pids: Set<Int32> = []
        var cold: [Double] = []
        var warm: [Double] = []
        for _ in 0..<12 {
            await engine.stop()
            var start = Date()
            _ = try await engine.embed(["where is the budget plan"], as: .query)
            cold.append(Date().timeIntervalSince(start) * 1_000)
            pids.insert(await worker.workerProcessIdentifier ?? 0)
            start = Date()
            _ = try await engine.embed(["the late invoice from the vendor"], as: .query)
            warm.append(Date().timeIntervalSince(start) * 1_000)
        }
        say("reload \(engine.modelID.prefix(28)): starts \(pids.count) cold_ms \(spread(cold, 0)) warm_ms \(spread(warm, 1))")
        await engine.stop()
    }
}
