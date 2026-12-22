import Foundation

@testable import RecallEmbeddings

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

    private static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        ((ContinuousClock.now - start) / .milliseconds(1) * 100).rounded() / 100
    }
}
