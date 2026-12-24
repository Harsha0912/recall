import FluidAudio
import Foundation
import RecallAudio
import RecallCore
import Testing

@Suite(.enabled(if: ProcessInfo.processInfo.environment["RECALL_LIVE_ASR"] == "1"))
struct LiveTranscriptionTests {
    let audio = URL(
        fileURLWithPath: ProcessInfo.processInfo.environment["RECALL_LIVE_ASR_FILE"]
            ?? "../bench/bench/.cache/clips/ami_60s.wav"
    )

    @Test func parakeetHearsMostOfTheReferenceWords() async throws {
        let samples = try AudioFileReader.samples(from: audio)
        let engine = SpeechModels.engine(for: .light)

        let segments = try await engine.transcribe(samples: samples)

        let reference = try String(
            contentsOf: audio.deletingPathExtension().appendingPathExtension("txt"),
            encoding: .utf8
        )
        let heard = Set(words(segments.map(\.text).joined(separator: " ")))
        let expected = words(reference)
        let found = expected.filter(heard.contains).count
        #expect(Double(found) / Double(expected.count) > 0.7)
    }

    @Test func theSpeechCheckAgreesWithReadingEveryWindow() async throws {
        let samples = try AudioFileReader.samples(from: audio)
        let threshold = SileroSpeechCheck.threshold
        let manager = try await VadManager(config: VadConfig(defaultThreshold: threshold))
        let check = SileroSpeechCheck()
        try #require(await eventually(within: 300) { await check.verdict(on: []) != .unknown })
        var heard = 0
        var quiet = 0
        for level in [Float(1), 0.1, 0.02, 0.005] {
            for start in stride(from: 0, to: samples.count, by: 16_000) {
                let part = samples[start..<min(start + 80_000, samples.count)].map { $0 * level }
                let all = try await manager.process(part)
                let voice = all.contains { $0.probability >= threshold }
                #expect(await check.verdict(on: part) == (voice ? .speech : .noSpeech))
                if voice { heard += 1 } else { quiet += 1 }
            }
        }
        #expect(heard > 0)
        #expect(quiet > 0)
    }

    @Test func theOfflineDiarizerFindsMoreThanOneSpeakerInAMeeting() async throws {
        let samples = try AudioFileReader.samples(from: audio)
        let diarizer = SpeechModels.offlineDiarizer()

        let turns = try await diarizer.speakerTurns(samples: samples)

        #expect(Set(turns.map(\.speakerID)).count > 1)
    }

    private func words(_ text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.letters.inverted)
            .filter { !$0.isEmpty }
    }
}

@Suite(.enabled(if: ProcessInfo.processInfo.environment["RECALL_LIVE_ASR"] == "1"))
struct LiveDiarizerMemoryTests {
    @Test func theOfflineDiarizerGivesItsMemoryBack() async throws {
        let audio = URL(
            fileURLWithPath: ProcessInfo.processInfo.environment["RECALL_LIVE_ASR_FILE"]
                ?? "../bench/bench/.cache/clips/ami_60s.wav"
        )
        let samples = try AudioFileReader.samples(from: audio)
        let diarizer = SpeechModels.offlineDiarizer()
        let before = footprintMegabytes()

        _ = try await diarizer.speakerTurns(samples: samples)
        let afterFirst = footprintMegabytes()
        _ = try await diarizer.speakerTurns(samples: samples)
        let afterSecond = footprintMegabytes()

        print(
            "footprint MB before \(before), after one run \(afterFirst), after two \(afterSecond)"
        )
        #expect(afterSecond - afterFirst < 200)
    }

    private func footprintMegabytes() -> Int {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        return status == 0 ? Int(info.ri_phys_footprint / 1_048_576) : -1
    }
}
