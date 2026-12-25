import Foundation
import RecallAudio
import RecallCore
import Testing

@Test func aChunkKnowsItsLengthAndEndTime() {
    let start = Date(timeIntervalSince1970: 100)
    let chunk = AudioChunk(
        stream: .system,
        startedAt: start,
        samples: Array(repeating: 0, count: 32_000)
    )

    #expect(chunk.sampleRate == AudioChunk.transcriptionSampleRate)
    #expect(chunk.duration == 2)
    #expect(chunk.endedAt == Date(timeIntervalSince1970: 102))
}

@Test func recorderIsNamedAudioAndIsOffBeforeStart() async throws {
    let recorder = AudioRecorder(context: try makeTestContext())

    #expect(recorder.name == "Audio")
    #expect(await recorder.statusLine() == "mic off, system off, 0 clips saved")
}
