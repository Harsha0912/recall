import CryptoKit
import FluidAudio
import Foundation
import RecallAudio

enum OfflineRuns {
    struct Turn { var start: Double; var end: Double; var speaker: String }

    static func voice(_ files: [String], minutes: Int) throws -> [Float] {
        let once = try AudioRuns.speech(files)
        let count = minutes * 60 * 16_000
        return (0..<count).map { once[$0 % once.count] }
    }

    static func report(_ name: String, turns: [Turn], before: Usage, peak: Double, wall: Double) {
        let text = turns.map { "\($0.start)|\($0.end)|\($0.speaker)" }.joined(separator: "\n")
        let digest = SHA256.hash(data: Data(text.utf8)).prefix(6)
            .map { String(format: "%02x", $0) }.joined()
        let after = Usage.of()
        say(
            "\(name): before \(f(before.footprint)) peak \(f(peak)) added \(f(peak - before.footprint)) "
                + "after \(f(after.footprint)) cpu_s \(f(after.cpu - before.cpu)) wall_s \(f(wall)) "
                + "turns \(turns.count) speakers \(Set(turns.map(\.speaker)).count) digest \(digest)"
        )
    }

    static func run(segments: Int, embeddings: Int, minutes: Int, files: [String]) async throws {
        let samples = try voice(files, minutes: minutes)
        let before = Usage.of()
        let watch = PeakWatch()
        let start = Date()
        var config = OfflineDiarizerConfig.default
        config.segmentation.batchSize = segments
        config.embedding.batchSize = embeddings
        nonisolated(unsafe) let manager = OfflineDiarizerManager(config: config)
        try await manager.prepareModels()
        let loaded = watch.take()
        let result = try await manager.process(audio: samples)
        let turns = result.segments.map {
            Turn(
                start: Double($0.startTimeSeconds), end: Double($0.endTimeSeconds),
                speaker: $0.speakerId
            )
        }
        report(
            "offline seg \(segments) emb \(embeddings) min \(minutes) load_peak \(f(loaded))",
            turns: turns, before: before, peak: watch.take(), wall: Date().timeIntervalSince(start)
        )
        watch.stop()
    }

    static func shipped(minutes: Int, files: [String]) async throws {
        let samples = try voice(files, minutes: minutes)
        let before = Usage.of()
        let watch = PeakWatch()
        let start = Date()
        let turns = try await SpeechModels.offlineDiarizer().speakerTurns(samples: samples).map {
            Turn(start: $0.start, end: $0.end, speaker: $0.speakerID)
        }
        report(
            "shipped min \(minutes)", turns: turns, before: before, peak: watch.take(),
            wall: Date().timeIntervalSince(start)
        )
        watch.stop()
    }
}
