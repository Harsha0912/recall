import Foundation
import RecallAudio
import RecallCore
import RecallStorage

enum SpeechWords {
    private static let rate = AudioChunk.transcriptionSampleRate
    private static let models = ["silero-vad", "speaker-diarization", "parakeet-tdt-0.6b-v2"]

    static func run(work: URL, _ setup: SpeechSetup) async throws {
        try SpeechFolder.useModels(models, from: work)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var chunker = AudioChunker(stream: .mic)
        var clips = chunker.append(try sound(work, setup), startingAt: start)
        clips += [chunker.finish()].compactMap { $0 }

        let check = SileroSpeechCheck()
        try await SpeechFolder.waitUntilLoaded(check)
        let database = try DatabaseBench.open(SpeechFolder.history(in: work))
        let second = SpeechModels.offlineDiarizer()
        let pipeline = TranscriptionPipeline(
            engine: SpeechModels.engine(for: .heavy),
            makeDiarizer: { _ in SpeechModels.liveDiarizer() },
            makeStretchDiarizer: { _ in second },
            database: database,
            storedAudio: nil
        )
        let cpu = Clock.processCPU()
        for clip in clips {
            let verdict = await check.verdict(on: clip.samples)
            let from = clip.startedAt.timeIntervalSince(start)
            print("ANSWER clip \(from) \(clip.duration) \(verdict)")
            guard verdict != .noSpeech else { continue }
            try await pipeline.handle(clip)
            await pipeline.waitUntilIdle()
        }
        await pipeline.finishStretches()
        print("METRIC words_cpu_ms \((Clock.processCPU() - cpu) * 1_000)")

        let rows = try database.transcripts.segments(from: .distantPast, to: .distantFuture)
        for row in rows where !row.text.isEmpty {
            let from = row.startedAt.timeIntervalSince(start)
            let to = row.endedAt.timeIntervalSince(start)
            print("ANSWER line \(from) \(to) \(row.speaker ?? "none"): \(row.text)")
        }
        let counts = await pipeline.counts()
        print("DONE lines \(rows.count) clips \(clips.count) failed \(counts.failed)")
        guard rows.count >= setup.wordLines.count - 3, counts.failed == 0 else {
            throw SpeechSetup.Invalid(description: "too few lines or a failed clip")
        }
    }

    private static func sound(_ work: URL, _ setup: SpeechSetup) throws -> [Float] {
        var random = SeededRandom(state: setup.wordSeed)
        func room(_ seconds: Double) -> [Float] {
            (0..<Int(seconds * Double(rate))).map { _ in
                (Float(random.next() >> 40) / Float(1 << 24) - 0.5) * 0.002
            }
        }
        var sound = room(2)
        for line in setup.wordLines {
            let voice = try SpeechSetup.samples(of: line.text, by: line.voice, in: work)
            var part = room(Double(voice.count) / Double(rate) + line.pause)
            for sample in voice.indices { part[sample] += voice[sample] * 0.5 }
            sound += part
        }
        var keys = room(40)
        var position = rate
        while position + 400 < keys.count - 5 * rate {
            let level = Float.random(in: 0.02...0.12, using: &random)
            for index in 0..<320 {
                keys[position + index] +=
                    Float.random(in: -0.5...0.5, using: &random) * level * exp(-Float(index) / 60)
            }
            position += Int(Double.random(in: 0.08...0.26, using: &random) * Double(rate))
        }
        return sound + keys
    }
}
