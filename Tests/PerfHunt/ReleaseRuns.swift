import Darwin
import Foundation
import RecallAudio

enum ReleaseRuns {
    static func held(_ name: String, chunk: [Float], make: () -> ([Float]) async throws -> Void) async throws {
        let base = Usage.of().footprint
        let kept: Double
        let ready: Double
        let trimmed: Double
        do {
            let use = make()
            let start = Date()
            try await use(chunk)
            ready = Date().timeIntervalSince(start) * 1_000
            for _ in 0..<4 { try await use(chunk) }
            kept = Usage.of().footprint - base
            malloc_zone_pressure_relief(nil, 0)
            trimmed = Usage.of().footprint - base
        }
        try await Task.sleep(for: .seconds(2))
        let freed = Usage.of().footprint - base
        malloc_zone_pressure_relief(nil, 0)
        let freedTrimmed = Usage.of().footprint - base
        let again = make()
        let start = Date()
        try await again(chunk)
        let reload = Date().timeIntervalSince(start) * 1_000
        let warmStart = Date()
        try await again(chunk)
        say(
            "held \(name): held_MB \(f(kept)) trimmed_MB \(f(trimmed)) after_release_MB \(f(freed)) release_and_trim_MB \(f(freedTrimmed)) first_ms \(f(ready, 0)) "
                + "reload_ms \(f(reload, 0)) warm_ms \(f(Date().timeIntervalSince(warmStart) * 1_000, 0))"
        )
    }

    static func run(_ files: [String]) async throws {
        let chunk = Array(try AudioRuns.speech(files).prefix(30 * 16_000))
        for _ in 0..<2 {
            try await held("transcriber", chunk: chunk) {
                let engine = SpeechModels.engine(for: .heavy)
                return { _ = try await engine.transcribe(samples: $0) }
            }
            try await held("speech check", chunk: chunk) {
                let check = SileroSpeechCheck()
                return { _ = await check.verdict(on: $0) }
            }
            try await held("live speakers", chunk: chunk) {
                let speakers = SpeechModels.liveDiarizer()
                return { _ = try await speakers.speakerTurns(samples: $0) }
            }
            try await held("all four", chunk: chunk) {
                let engine = SpeechModels.engine(for: .heavy)
                let check = SileroSpeechCheck()
                let mic = SpeechModels.liveDiarizer()
                let system = SpeechModels.liveDiarizer()
                return {
                    _ = await check.verdict(on: $0)
                    _ = try await engine.transcribe(samples: $0)
                    _ = try await mic.speakerTurns(samples: $0)
                    _ = try await system.speakerTurns(samples: $0)
                }
            }
        }
    }
}
