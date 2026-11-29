import Foundation
import RecallAudio
import RecallCore
import Testing

/// Runs the real Parakeet model on a real recording. Off by default, because
/// it downloads the model; CI never runs it. Run it with:
///
///     RECALL_LIVE_ASR=1 swift test --filter LiveTranscription
///
/// `RECALL_LIVE_ASR_FILE` picks the recording (16 kHz or anything
/// AVFoundation reads), with its reference text in a `.txt` file next to it.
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

/// Prints how much memory the offline diarizer holds while it runs and after
/// it lets its models go. Off by default, like the tests above.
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
        // A second run must not add a second copy of the models.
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
