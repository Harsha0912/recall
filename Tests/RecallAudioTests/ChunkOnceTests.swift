import Foundation
import RecallCore
import Testing

@testable import RecallAudio

final class SampleNumbers: @unchecked Sendable {
    private let lock = NSLock()
    private var next = 0

    func take(seconds: Double) -> [Float] {
        let count = Int(seconds * TestAudio.rate)
        return lock.withLock {
            defer { next += count }
            return (next..<next + count).map { 0.1 + Float($0) * 1e-7 }
        }
    }
}

private func expectEachSampleOnce(_ chunks: [AudioChunk]) {
    let samples = chunks.flatMap(\.samples)
    #expect(Set(samples).count == samples.count)
    for stream in AudioStream.allCases {
        let ordered = chunks.filter { $0.stream == stream }.sorted { $0.startedAt < $1.startedAt }
        for (earlier, later) in zip(ordered, ordered.dropFirst()) {
            #expect(earlier.endedAt <= later.startedAt.addingTimeInterval(0.001))
        }
    }
}

@Test func aCallModeSessionSavesEachSystemSampleOnce() async throws {
    let rig = try SystemAudioRig()
    let numbers = SampleNumbers()
    try await rig.recorder.start()
    await rig.recorder.apply(RecordingState(callMode: true))

    for second in stride(from: 0, to: 84, by: 2) {
        rig.source.push(numbers.take(seconds: 2), startingAt: rig.at(Double(second)))
        await rig.survey(at: Double(second + 2))
    }
    await rig.recorder.apply(RecordingState(callMode: false))

    let chunks = await rig.finish()
    #expect(chunks.reduce(0) { $0 + $1.samples.count } == 84 * Int(TestAudio.rate))
    expectEachSampleOnce(chunks)
}

@Test func noSampleLandsInTwoChunksAcrossEverySwitch() async throws {
    let rig = try SystemAudioRig(withMic: true)
    let numbers = SampleNumbers()
    var clock = 0.0
    func play(_ seconds: Double) async {
        rig.mic?.push(numbers.take(seconds: seconds), startingAt: rig.at(clock))
        rig.source.push(numbers.take(seconds: seconds), startingAt: rig.at(clock))
        clock += seconds
        await rig.survey(at: clock)
    }
    try await rig.recorder.start()
    var state = RecordingState(callMode: true)
    await rig.recorder.apply(state)
    await play(12)

    rig.source.setApps([
        ListedApp(processID: 10, bundleID: "com.example.call"),
        ListedApp(processID: 20, bundleID: "com.example.player"),
    ])
    await play(5)
    await play(5)

    rig.source.interrupt()
    rig.mic?.interrupt()
    await rig.recorder.apply(RecordingState(callMode: false))
    await rig.recorder.apply(state)
    await play(6)

    state.isAway = true
    await rig.recorder.apply(state)
    state.isAway = false
    await rig.recorder.apply(state)
    await play(6)

    await rig.recorder.apply(RecordingState(paused: true, callMode: true))
    await rig.recorder.apply(state)
    await play(25)
    await rig.recorder.discardBuffered()
    await play(6)

    await rig.recorder.stop()
    await rig.recorder.waitForChunkHandler()
    let chunks = rig.handler.chunks
    #expect(chunks.contains { $0.stream == .mic })
    #expect(chunks.contains { $0.stream == .system })
    expectEachSampleOnce(chunks)
}
