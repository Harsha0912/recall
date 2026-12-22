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

    static let shortTexts = ["Okay", "Yes", "No", "Thanks", "Right", "Sure", "Hello", "Good", "", "Hi."]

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
        var short: [Double] = []
        for _ in 0..<5 {
            for word in shortTexts {
                let start = Date()
                _ = try await engine.embed([word], as: .document)
                short.append(Date().timeIntervalSince(start) * 1_000)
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
                + "search_ms \(f(middle(each), 2)) one_word_ms \(f(middle(short), 1)) restart_ms \(f(middle(again), 0)) "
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

    static func file(_ name: String) -> URL {
        let root = ProcessInfo.processInfo.environment["PERF_DIR"] ?? NSTemporaryDirectory()
        return URL(fileURLWithPath: root).appendingPathComponent("same-\(name).json")
    }

    static func manyTexts() -> [String] {
        shortTexts + (0..<400).flatMap { serial in
            Scene.allCases.map { scene in
                var maker = ScreenMaker(scene, serial: serial)
                let text = maker.next(at: day0.addingTimeInterval(Double(serial) * 60)).text
                return String(text.dropFirst((serial % 9) * 170).prefix(120 + (serial * 37) % 1_080))
            }
        }
    }

    static func manyQuestions() -> [String] {
        var random = Seeded(state: 77)
        return questions + (0..<290).map { _ in
            (0..<(1 + Int(random.next() % 7))).map { _ in
                ScreenMaker.words[Int(random.next() % UInt64(ScreenMaker.words.count))]
            }.joined(separator: " ")
        }
    }

    static func keep(_ name: String) async throws {
        let engine: any EmbeddingEngine = try TextRuns.workerEngine()
        var vectors: [[Float]] = []
        for text in manyTexts() { vectors += try await engine.embed([text], as: .document) }
        for question in manyQuestions() { vectors += try await engine.embed([question], as: .query) }
        await engine.stop()
        try JSONEncoder().encode(vectors).write(to: file(name))
        say("same kept \(name) \(vectors.count)")
    }

    static func same() throws {
        let count = manyTexts().count
        let old = try JSONDecoder().decode([[Float]].self, from: Data(contentsOf: file("before")))
        let new = try JSONDecoder().decode([[Float]].self, from: Data(contentsOf: file("after")))
        func best(_ queries: ArraySlice<[Float]>, _ documents: ArraySlice<[Float]>) -> [[(Int, Float)]] {
            queries.map { query in
                Array(
                    documents.enumerated().map { ($0.offset, VectorMath.dot(query, $0.element)) }
                        .sorted { ($0.1, -$0.0) > ($1.1, -$1.0) }.prefix(20)
                )
            }
        }
        let now = best(old[count...], old[..<count])
        for (name, other) in [
            ("all_new", best(new[count...], new[..<count])),
            ("new_search_old_index", best(new[count...], old[..<count])),
        ] {
            var orders = 0
            var sets = 0
            var widest: Float = 0
            for (mine, theirs) in zip(other, now) {
                if mine.map(\.0) == theirs.map(\.0) { orders += 1 }
                if Set(mine.map(\.0)) == Set(theirs.map(\.0)) { sets += 1 }
                for (left, right) in zip(mine, theirs) { widest = max(widest, abs(left.1 - right.1)) }
            }
            say(
                "same \(name): searches \(now.count) texts \(count) same_top20_in_order \(orders) "
                    + "same_top20 \(sets) widest_score_change \(widest)"
            )
        }
        let worst = zip(old, new).flatMap { zip($0, $1).map { abs($0 - $1) } }.max() ?? 9
        let identical = zip(old, new).count { $0 == $1 }
        say("same identical_vectors \(identical) worst_difference \(worst) sizes \(old.count) \(new.count)")
    }
}
