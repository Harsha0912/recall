import Foundation

@testable import RecallEmbeddings
@testable import RecallStorage

@available(macOS 15.0, *)
enum PerfModel {
    static let queries = [
        "budget", "the doctor appointment", "where did I read about solar panels",
        "email from the landlord about the lease renewal", "flight to denver",
        "that recipe with chickpeas and lemon", "quarterly report draft", "password reset page",
        "who mentioned the conference next spring", "swift concurrency actor example",
    ]

    static func run(in folder: URL) async throws {
        let models = ModelFolder(root: folder.appendingPathComponent("models"))
        for (name, model) in [("light", EmbeddingModel.potionBase8M), ("heavy", .bgeSmallEnglish)] {
            if !models.isDownloaded(model) {
                let start = ContinuousClock.now
                try await models.download(model)
                print("MODEL \(name) download \(milliseconds(since: start))")
            }
            let engine = HuggingFaceEmbeddingEngine(model: model, folder: models)
            var start = ContinuousClock.now
            try await engine.prepare()
            let load = milliseconds(since: start)
            start = ContinuousClock.now
            _ = try await engine.embed(["the first query"], as: .query)
            let first = milliseconds(since: start)
            var each: [Double] = []
            for query in queries + queries + queries {
                start = ContinuousClock.now
                _ = try await engine.embed([query], as: .query)
                each.append(milliseconds(since: start))
            }
            each.sort()
            print(
                "MODEL \(name) load \(load) first \(first) middle \(each[each.count / 2]) "
                    + "worst \(each[each.count - 1])"
            )
        }
    }

    static func speech(in folder: URL) async throws {
        let models = ModelFolder(root: folder.appendingPathComponent("models"))
        var random = PerfRandom(state: 5)
        let lines = (0..<960).map { _ in
            (0..<Int.random(in: 6...22, using: &random))
                .map { _ in PerfText.words[Int.random(in: 0..<3_000, using: &random)] }
                .joined(separator: " ")
        }
        let joined = lines.indices.dropFirst().dropLast().map {
            lines[($0 - 1)...($0 + 1)].joined(separator: "\n")
        }
        for (name, model) in [("light", EmbeddingModel.potionBase8M), ("heavy", .bgeSmallEnglish)] {
            if !models.isDownloaded(model) { try await models.download(model) }
            let engine = HuggingFaceEmbeddingEngine(model: model, folder: models)
            try await engine.prepare()
            _ = try await engine.embed(Array(lines.prefix(16)), as: .document)
            for (kind, texts) in [("line", lines), ("joined", joined), ("joined again", joined)] {
                let start = ContinuousClock.now
                for from in stride(from: 0, to: texts.count, by: 16) {
                    let batch = Array(texts[from..<min(from + 16, texts.count)])
                    _ = try await engine.embed(batch, as: .document)
                }
                let each = milliseconds(since: start) / Double(texts.count)
                print("SPEED\t\(name)\t\(kind)\t\(each) ms a text")
            }
        }
        let database = try Perf.open(folder).database
        func number(_ sql: String) throws -> Int {
            let statement = try database.prepare(sql)
            return try statement.step() ? statement.int(at: 0) : 0
        }
        let count = try number("SELECT count(*) FROM transcript_embeddings")
        for model in [EmbeddingModel.potionBase8M, .bgeSmallEnglish] {
            let bytes = model.id == EmbeddingModel.potionBase8M.id ? 512 : 768
            let before = try number("PRAGMA page_count") - number("PRAGMA freelist_count")
            try database.execute(
                """
                INSERT INTO transcript_embeddings (transcript_id, model, chunk, vector)
                SELECT transcript_id, '\(model.id)', 1000, randomblob(\(bytes))
                FROM transcript_embeddings WHERE model = '\(PerfEngine.model)' ORDER BY 1
                """
            )
            let pages = try number("PRAGMA page_count") - number("PRAGMA freelist_count") - before
            let size = try number("PRAGMA page_size")
            print("SIZE\t\(model.id)\t\(count) lines\t\(pages * size / count) bytes a line")
        }
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        ((ContinuousClock.now - start) / .milliseconds(1) * 100).rounded() / 100
    }
}
