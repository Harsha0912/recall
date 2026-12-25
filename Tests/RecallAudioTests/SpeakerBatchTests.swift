import CoreML
import FluidAudio
import Foundation
import Testing
import os

@testable import RecallAudio

@Test func theOfflineSpeakerPassReadsEightWindowsAtATimeAndChangesNothingElse() {
    let ours = FluidOfflineDiarizer.config
    var expected = OfflineDiarizerConfig.default
    #expect(expected.segmentation.batchSize == 32)
    expected.segmentation.batchSize = 8

    #expect(String(describing: ours) == String(describing: expected))
}

@Test func theSecondSpeakerPassStaysOffTheGraphicsChipFromMacOS15() async throws {
    struct Stop: Error {}
    let asked = OSAllocatedUnfairLock<[MLComputeUnits]>(initialState: [])
    let diarizer = FluidOfflineDiarizer { _, configuration in
        let units = configuration.computeUnits
        asked.withLock { $0.append(units) }
        throw Stop()
    }

    await #expect(throws: TranscriptionError.self) { try await diarizer.prepare() }

    if #available(macOS 15, *) {
        #expect(asked.withLock { $0 } == [.cpuAndNeuralEngine])
    } else {
        #expect(asked.withLock { $0 } == [.all])
    }
}

@Suite(.enabled(if: ProcessInfo.processInfo.environment["RECALL_LIVE_ASR"] == "1"))
struct LiveSpeakerBatchTests {
    @Test func smallerBatchesFindTheSameTurns() async throws {
        let audio = URL(
            fileURLWithPath: ProcessInfo.processInfo.environment["RECALL_LIVE_ASR_FILE"]
                ?? "../bench/bench/.cache/clips/ami_10min.wav"
        )
        let samples = try AudioFileReader.samples(from: audio)
        try #require(samples.count >= 90 * AudioChunk.transcriptionSampleRate)
        nonisolated(unsafe) let manager = OfflineDiarizerManager(config: .default)
        try await manager.prepareModels(configuration: FluidOfflineDiarizer.modelConfiguration)
        let before = try await manager.process(audio: samples).segments
            .filter { !$0.speakerId.isEmpty }
            .map {
                SpeakerTurn(
                    start: TimeInterval($0.startTimeSeconds),
                    end: TimeInterval($0.endTimeSeconds),
                    speakerID: $0.speakerId
                )
            }
            .sorted { $0.start < $1.start }

        let after = try await FluidOfflineDiarizer().speakerTurns(samples: samples)

        #expect(!after.isEmpty)
        #expect(after == before)
    }
}
