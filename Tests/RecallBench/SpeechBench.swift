import Foundation
import RecallAudio
import RecallCore

enum SpeechBench {
    static func run() async throws {
        print("== Speech models (synthetic 30 s chunk, a lower bound: little real speech)")
        let rate = Double(AudioChunk.transcriptionSampleRate)
        let chunk = AudioBench.samples(seconds: 30, rate: rate, speaking: true)

        let engine = ParakeetEngine(tier: .heavy)
        let loadCPU = Clock.processCPU()
        let loadWall = Clock.wall()
        try await engine.prepare()
        print(
            String(
                format: "  Parakeet v2 load: %.0f ms cpu, %.0f ms wall",
                (Clock.processCPU() - loadCPU) * 1_000,
                (Clock.wall() - loadWall) * 1_000
            )
        )
        let transcribe = try await measureAsync("Parakeet transcribe, 30 s chunk", calls: 3) {
            _ = try await engine.transcribe(samples: chunk)
        }
        report(transcribe, every: 30)

        let diarizer = FluidDiarizer()
        let diarizerCPU = Clock.processCPU()
        let diarizerWall = Clock.wall()
        try await diarizer.prepare()
        print(
            String(
                format: "  live diarizer load: %.0f ms cpu, %.0f ms wall",
                (Clock.processCPU() - diarizerCPU) * 1_000,
                (Clock.wall() - diarizerWall) * 1_000
            )
        )
        let turns = try await measureAsync("live diarizer, 30 s chunk", calls: 3) {
            _ = try await diarizer.speakerTurns(samples: chunk)
        }
        report(turns, every: 30)
    }
}
