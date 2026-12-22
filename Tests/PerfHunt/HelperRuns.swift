import Darwin
import Foundation
import RecallCore
import RecallEmbeddings

enum HelperRuns {
    static let questions = [
        "where is the budget plan", "late invoice from the vendor", "when does my plane leave",
        "who approved the contract", "error in the build log", "meeting notes about hiring",
        "the customer survey results", "how do I reset the token", "chat about the launch",
        "terminal command that failed",
    ]

    static func texts() -> [String] {
        (0..<40).flatMap { serial in
            Scene.allCases.map { scene in
                var maker = ScreenMaker(scene, serial: serial)
                let shot = maker.next(at: day0.addingTimeInterval(Double(serial) * 60))
                return String(shot.text.dropFirst((serial % 4) * 300).prefix(1_200))
            }
        }
    }

    static func evict(_ file: URL) throws -> Double {
        let descriptor = open(file.path, O_RDONLY)
        defer { close(descriptor) }
        let size = Int(lseek(descriptor, 0, SEEK_END))
        guard let place = mmap(nil, size, PROT_READ, MAP_SHARED, descriptor, 0), place != MAP_FAILED
        else { throw CocoaError(.fileReadUnknown) }
        defer { munmap(place, size) }
        msync(place, size, MS_INVALIDATE)
        var pages = [CChar](repeating: 0, count: size / Int(getpagesize()) + 1)
        mincore(place, size, &pages)
        return Double(pages.count { $0 & 1 != 0 }) / Double(pages.count) * 100
    }

    static func run() async throws {
        let worker = try TextRuns.workerEngine()
        let engine: any EmbeddingEngine = worker
        func usage() async -> Usage { Usage.of(await worker.workerProcessIdentifier ?? 0) }
        try await engine.prepare()
        let loaded = await usage()
        let documents = texts()
        var vectors: [[Float]] = []
        for text in documents { vectors += try await engine.embed([text], as: .document) }
        let used = await usage()
        var each: [Double] = []
        for _ in 0..<4 {
            for question in questions {
                let start = Date()
                let vector = try await engine.embed([question], as: .query)
                each.append(Date().timeIntervalSince(start) * 1_000)
                if vectors.count < documents.count + questions.count { vectors += vector }
            }
        }
        try await Task.sleep(for: .seconds(2))
        let rested = await usage()
        var again: [Double] = []
        var cold: [Double] = []
        let file = ModelFolder.standard().url(for: .bgeSmallEnglish)
            .appendingPathComponent("model.safetensors")
        var left = 0.0
        for round in 0..<10 {
            await engine.stop()
            try await Task.sleep(for: .milliseconds(200))
            if round % 2 == 1 { left = max(left, try evict(file)) }
            let start = Date()
            _ = try await engine.embed([questions[0]], as: .query)
            let took = Date().timeIntervalSince(start) * 1_000
            if round % 2 == 1 { cold.append(took) } else { again.append(took) }
        }
        await engine.stop()
        let middle = { (values: [Double]) in values.sorted()[values.count / 2] }
        say(
            "helper loaded_MB \(f(loaded.footprint)) used_MB \(f(rested.footprint)) peak_MB \(f(rested.lifetimePeak)) "
                + "cpu_ms_per_text \(f((used.cpu - loaded.cpu) * 1_000 / Double(documents.count), 2)) "
                + "search_ms \(f(middle(each), 2)) restart_ms \(f(middle(again), 0)) "
                + "restart_cold_ms \(f(middle(cold), 0)) still_cached_pct \(f(left, 0)) "
                + "\(try compare(vectors, documents: documents.count))"
        )
    }

    static func compare(_ vectors: [[Float]], documents: Int) throws -> String {
        let root = ProcessInfo.processInfo.environment["PERF_DIR"] ?? NSTemporaryDirectory()
        let file = URL(fileURLWithPath: root).appendingPathComponent("helper-reference.json")
        guard let data = try? Data(contentsOf: file) else {
            try JSONEncoder().encode(vectors).write(to: file)
            return "reference"
        }
        let reference = try JSONDecoder().decode([[Float]].self, from: data)
        let worst = zip(vectors, reference).flatMap { zip($0, $1).map { abs($0 - $1) } }.max() ?? 9
        func best(_ all: [[Float]]) -> [[Int]] {
            all[documents...].map { query in
                (0..<documents).map { ($0, VectorMath.dot(query, all[$0])) }
                    .sorted { ($0.1, -$0.0) > ($1.1, -$1.0) }.prefix(10).map(\.0)
            }
        }
        let mine = best(vectors)
        let theirs = best(reference)
        let same = zip(mine, theirs).count { $0 == $1 }
        return "worst_difference \(worst) same_top10 \(same) of \(theirs.count)"
    }
}
