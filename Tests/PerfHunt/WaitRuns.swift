import Foundation
import RecallCore
import RecallEmbeddings

enum WaitRuns {
    static func run() async throws {
        let worker = try TextRuns.workerEngine()
        let engine: any EmbeddingEngine = worker
        try await engine.prepare()
        let pieces = Array(HelperRuns.texts().prefix(160))
        let chunks = stride(from: 0, to: 160, by: 16).map { Array(pieces[$0..<$0 + 16]) }
        func ask() async throws -> Double {
            let start = Date()
            _ = try await engine.embed(["where is the budget plan"], as: .query)
            return Date().timeIntervalSince(start) * 1_000
        }
        var quiet: [Double] = []
        for _ in 0..<40 { quiet.append(try await ask()) }
        var busy: [Double] = []
        for round in 0..<30 {
            let batch = chunks[round % chunks.count]
            let work = Task(priority: .background) { try await engine.embed(batch, as: .document) }
            try await Task.sleep(for: .milliseconds(20 + (round * 37) % 700))
            busy.append(try await ask())
            _ = try await work.value
        }
        var one: [Double] = []
        for round in 0..<30 {
            let batch = chunks[round % chunks.count]
            let work = Task(priority: .background) {
                for text in batch { _ = try await engine.embed([text], as: .document) }
            }
            try await Task.sleep(for: .milliseconds(20 + (round * 37) % 700))
            one.append(try await ask())
            try await work.value
        }
        var stopped: [Double] = []
        for _ in 0..<15 {
            await engine.stop()
            stopped.append(try await ask())
        }
        await engine.stop()
        say(
            "wait \(engine.modelID.prefix(24)): quiet_ms \(spread(quiet, 1)) | while_indexing_ms \(spread(busy, 0)) "
                + "| one_text_at_a_time_ms \(spread(one, 0)) | not_running_ms \(spread(stopped, 0))"
        )
    }

    static func turns() async throws {
        let worker = try TextRuns.workerEngine()
        let engine: any EmbeddingEngine = worker
        let begin = Date()
        try await engine.prepare()
        let started = Date().timeIntervalSince(begin) * 1_000
        let pieces = Array(HelperRuns.texts().prefix(160))
        let batches = stride(from: 0, to: 160, by: 16).map { Array(pieces[$0..<$0 + 16]) }
        func ask() async throws -> Double {
            let start = Date()
            _ = try await engine.embed(["where is the budget plan"], as: .query)
            return Date().timeIntervalSince(start) * 1_000
        }
        let first = try await ask()
        var quiet: [Double] = []
        for _ in 0..<10 { quiet.append(try await ask()) }
        var waits: [[Double]] = [[], [], []]
        for round in 0..<10 {
            for turn in 0..<3 {
                let which = (round + turn) % 3
                let batch = batches[round]
                let work = Task(priority: .background) {
                    if which == 1 {
                        for text in batch { _ = try await engine.embed([text], as: .document) }
                    } else {
                        _ = try await engine.embed(batch, as: .document)
                    }
                }
                try await Task.sleep(for: .milliseconds(20 + (round * 67) % 600))
                waits[which].append(try await ask())
                try await work.value
            }
        }
        var restarts: [Double] = []
        for _ in 0..<5 {
            await engine.stop()
            restarts.append(try await ask())
        }
        await engine.stop()
        let shown = waits.map { $0.map { f($0, 0) }.joined(separator: ",") }
        say(
            "turns \(engine.modelID.prefix(24)) start_ms \(f(started, 0)) first_ms \(f(first, 1)) "
                + "quiet \(quiet.map { f($0, 1) }.joined(separator: ",")) not-running \(restarts.map { f($0, 0) }.joined(separator: ",")) "
                + "while-indexing main \(shown[0]) each \(shown[1]) main-again \(shown[2])"
        )
    }
}
