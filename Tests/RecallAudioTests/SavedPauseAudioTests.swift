import Foundation
import RecallCore
import Testing
import os

@testable import RecallAudio

private let app = ListedApp(processID: 10, bundleID: "com.example.call")

private final class SavedSwitches: Sendable {
    private let paused = OSAllocatedUnfairLock(initialState: false)
    var isPaused: Bool { paused.withLock { $0 } }
    func set(_ value: Bool) { paused.withLock { $0 = value } }
    var state: RecordingState { RecordingState(paused: isPaused, callMode: true) }
}

private func rig(
    _ saved: SavedSwitches,
    countsAsAway: Bool = true
) async throws -> SystemAudioRig {
    let rig = try SystemAudioRig(
        savedControl: { saved.state },
        isAway: { countsAsAway && saved.isPaused }
    )
    try await rig.recorder.start()
    await rig.recorder.apply(RecordingState(callMode: true))
    return rig
}

private func samples(of level: Float, in chunks: [AudioChunk]) -> Int {
    chunks.reduce(0) { $0 + $1.samples.count { abs($0 - level) < 0.0001 } }
}

@Test func systemSoundIsNotSavedAfterASavedPauseTheRecorderNeverHeardAbout() async throws {
    let saved = SavedSwitches()
    let rig = try await rig(saved, countsAsAway: false)
    rig.source.play([app.processID: 0.2], seconds: 3, from: rig.at(0))
    await rig.survey(at: 3)

    saved.set(true)
    rig.source.play([app.processID: 0.4], seconds: 40, from: rig.at(3))
    await rig.survey(at: 43)

    #expect(await rig.finish().isEmpty)
}

@Test func systemSoundFromDuringASavedPauseStaysOutAfterAResume() async throws {
    let saved = SavedSwitches()
    let rig = try await rig(saved)
    rig.source.play([app.processID: 0.2], seconds: 3, from: rig.at(0))
    await rig.survey(at: 3)
    saved.set(true)
    rig.source.play([app.processID: 0.4], seconds: 5, from: rig.at(3))
    await rig.survey(at: 8)
    saved.set(false)
    rig.source.play([app.processID: 0.2], seconds: 5, from: rig.at(8))
    await rig.survey(at: 13)
    saved.set(true)
    rig.source.play([app.processID: 0.4], seconds: 5, from: rig.at(13))
    await rig.survey(at: 18)
    saved.set(false)

    let chunks = await rig.finish()
    #expect(samples(of: 0.4, in: chunks) == 0)
}
