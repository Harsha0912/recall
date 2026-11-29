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
