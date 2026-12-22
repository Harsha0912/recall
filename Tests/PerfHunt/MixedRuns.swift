import Foundation
import RecallAudio
import RecallCore

@testable import RecallKit
@testable import RecallStorage

enum MixedRuns {
    static func run(seconds: Int, files: [String]) async throws {
        let chunk = Array(try AudioRuns.speech(files).prefix(30 * 16_000))
        let samples = Task.detached { () -> [Double] in
            var all: [Double] = []
            while !Task.isCancelled {
                all.append(Usage.of().footprint)
                try? await Task.sleep(for: .seconds(1))
            }
            return all
        }
        async let video: Void = PacedVideo.run(
            width: 2_056, height: 1_328, frames: seconds * 5, gap: 0.19, step: 1
        )
        async let saved = Self.screenText(ticks: seconds * 5)
        async let spoken = Self.speech(chunk, rounds: seconds / 10)
        let (_, digest, words) = try await (video, saved, spoken)
        try await Task.sleep(for: .seconds(5))
        let quiet = Usage.of().footprint
        samples.cancel()
        let all = await samples.value
        say(
            "mixed seconds \(seconds): middle_MB \(f(all.sorted()[all.count / 2])) mean_MB \(f(all.reduce(0, +) / Double(all.count))) "
                + "quiet_MB \(f(quiet)) words \(words) \(digest)"
        )
    }

    static let engine = SpeechModels.engine(for: .heavy)
    static let check = SileroSpeechCheck()
    static let speakers = [SpeechModels.liveDiarizer(), SpeechModels.liveDiarizer()]

    static func speech(_ chunk: [Float], rounds: Int) async throws -> Int {
        var words = 0
        for round in 0..<rounds {
            let start = Date()
            _ = await check.verdict(on: chunk)
            words += try await engine.transcribe(samples: chunk)
                .reduce(0) { $0 + $1.text.split(separator: " ").count }
            for speaker in speakers { _ = try await speaker.speakerTurns(samples: chunk) }
            if round < rounds - 1 {
                try await Task.sleep(for: .seconds(max(0, 10 - Date().timeIntervalSince(start))))
            }
        }
        return words
    }

    static func screenText(ticks: Int) async throws -> String {
        let folder = try scratch("mixed")
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
        let feed = Feed()
        let pipeline = CapturePipeline(
            provider: feed, store: database.moments, exclusions: .defaults, shortestUpdateGap: 30
        )
        var maker = ScreenMaker(.terminal)
        for tick in 0..<ticks {
            autoreleasepool {
                feed.current = maker.next(at: day0.addingTimeInterval(Double(tick) * 2))
                _ = try? pipeline.captureOnce()
            }
            try await Task.sleep(for: .milliseconds(190))
        }
        return try TextRuns.check(database).components(separatedBy: ", ").last ?? ""
    }
}
