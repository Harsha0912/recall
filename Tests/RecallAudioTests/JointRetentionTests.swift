import Foundation
import RecallCore
import Testing

@testable import RecallAudio

private let protectedPlayer = PlaybackSilence(
    processID: 30,
    bundleID: "com.google.Chrome",
    name: "Browser",
    situation: "is protected",
    fallback: "privacy"
)

private let forcedHold = AudioSilence(
    bundleIDs: [],
    everything: true,
    reason: "forced hold",
    whilePlaying: [protectedPlayer]
)

@Test func jointHoldDoesNotAccumulateEveryQuietPulse() async throws {
    let browser = AudioProcess(objectID: 7, processID: 30)
    let watch = FakeOutputWatch([browser])
    let rig = try SystemAudioRig(silence: forcedHold, outputWatch: watch)
    try await rig.recorder.start()
    await rig.recorder.apply(RecordingState(callMode: true))
    let reads = watch.reads
    for i in 1...256 {
        rig.clock.set(rig.at(Double(i * 2 - 1)))
        watch.fire(.output(objectID: browser.objectID))
        await rig.survey(at: Double(i * 2))
    }
    #expect(watch.reads == reads + 256)
    let ranges = rig.input.lock.withLock { rig.input.history.ranges(for: protectedPlayer) }
    #expect(ranges.count == 1)
    #expect(ranges.first?.until == nil)
    #expect(rig.input.statusNote() == "silenced: forced hold")
    #expect(rig.input.heldSeconds == 0)
    #expect(rig.input.ledger.snapshot.released == 0)
    rig.survey.set(AudioSilence(bundleIDs: [], whilePlaying: [protectedPlayer]))
    await rig.survey(at: 514)
    await rig.survey(at: 528)
    let remaining = rig.input.lock.withLock { rig.input.history.ranges(for: protectedPlayer) }
    #expect(remaining.isEmpty)
    _ = await rig.finish()
}

@Test(arguments: [false, true])
func forcedHoldRejectsQueuedAudioAndRetainsOpenPlayback(playing: Bool) async throws {
    var browser = AudioProcess(objectID: 7, processID: 30)
    let watch = FakeOutputWatch([browser])
    let clear = AudioSilence(bundleIDs: [])
    let rig = try SystemAudioRig(silence: clear, outputWatch: watch)
    try await rig.recorder.start()
    await rig.recorder.apply(RecordingState(callMode: true))
    rig.survey.set(forcedHold)
    await rig.survey(at: 2)
    rig.clock.set(rig.at(3))
    browser.isRunningOutput = playing
    watch.set([browser])
    for i in 1...128 {
        let peer = AudioProcess(
            objectID: UInt32(i + 10),
            processID: Int32(i + 100),
            parentProcessID: 30
        )
        watch.set([browser, peer])
    }
    watch.set([browser])
    let recent = rig.input.lock.withLock { rig.input.history.ranges(for: protectedPlayer) }
    #expect(recent.count == (playing ? 66 : 65))
    rig.clock.set(rig.at(15))
    watch.setReadable(false)
    watch.fire(.list)
    await rig.survey(at: 16)
    let ranges = rig.input.lock.withLock { rig.input.history.ranges(for: protectedPlayer) }
    #expect(ranges.count == (playing ? 2 : 1))
    #expect(ranges.allSatisfy { $0.until == nil })
    #expect(ranges.contains { $0.reason == .readFailed })
    watch.setReadable(true)
    rig.survey.set(clear)
    let stale = rig.input.lock.withLock { rig.input.session - 1 }
    await rig.input.refreshFilter(session: stale)
    #expect(rig.input.statusNote() == "silenced: forced hold")
    await rig.survey(at: 18)
    let rate = AudioChunk.transcriptionSampleRate
    let disputed = [Float](repeating: 0.7, count: rate)
    let permitted = [Float](repeating: 0.2, count: rate)
    rig.clock.set(rig.at(19.5))
    rig.source.push(playing ? disputed : permitted, startingAt: rig.at(18.25))
    await rig.survey(at: 20)
    #expect(abs(rig.input.ledger.snapshot.released - (playing ? 0.0 : 1.0)) < 0.00001)
    rig.clock.set(rig.at(21))
    browser.isRunningOutput = false
    watch.set([browser])
    await rig.survey(at: 22)
    await rig.survey(at: 36)
    rig.clock.set(rig.at(37.5))
    rig.source.push(disputed, startingAt: rig.at(16.5))
    rig.source.push(permitted, startingAt: rig.at(36.25))
    await rig.survey(at: 38)
    let chunks = await rig.finish()
    let samples = chunks.flatMap(\.samples)
    #expect(samples.count == (playing ? 1 : 2) * rate)
    #expect(samples.allSatisfy { abs($0 - 0.2) < 0.0001 })
}

@Test(arguments: [false, true], [false, true])
func muteExitKeepsTheClosingPlayersIdentity(related: Bool, gone: Bool) async throws {
    let browser = AudioProcess(objectID: 7, processID: 30)
    let peer = AudioProcess(
        objectID: 8,
        processID: 31,
        parentProcessID: related ? 30 : 10,
        isRunningOutput: true
    )
    let watch = FakeOutputWatch([browser, peer])
    let rig = try SystemAudioRig(silence: forcedHold, outputWatch: watch)
    try await rig.recorder.start()
    await rig.recorder.apply(RecordingState(callMode: true))
    rig.survey.set(AudioSilence(bundleIDs: [], whilePlaying: [protectedPlayer]))
    rig.survey.onNextAnswer {
        var stopped = peer
        stopped.isRunningOutput = false
        watch.set(gone ? [browser] : [browser, stopped])
    }
    await rig.survey(at: 4)
    let expected: SystemAudioFilter = related ? .hearingNothing : .leavingOut([])
    #expect(rig.source.filters.last == expected)
    let rate = AudioChunk.transcriptionSampleRate
    rig.clock.set(rig.at(5.5))
    rig.source.push([Float](repeating: related ? 0.7 : 0.2, count: rate), startingAt: rig.at(4.25))
    await rig.survey(at: 6)
    #expect(rig.source.filters.last == .leavingOut([]))
    rig.clock.set(rig.at(7.5))
    rig.source.push([Float](repeating: 0.2, count: rate), startingAt: rig.at(6.25))
    await rig.survey(at: 8)
    let chunks = await rig.finish()
    let samples = chunks.flatMap(\.samples)
    #expect(samples.count == (related ? 1 : 2) * rate)
    #expect(samples.allSatisfy { abs($0 - 0.2) < 0.0001 })
}

@Test func aQuietPulseAndANewOpenIntervalSurviveForcedMuteTogether() async throws {
    var browser = AudioProcess(objectID: 7, processID: 30)
    let watch = FakeOutputWatch([browser])
    let rig = try SystemAudioRig(silence: forcedHold, outputWatch: watch)
    try await rig.recorder.start()
    await rig.recorder.apply(RecordingState(callMode: true))
    rig.clock.set(rig.at(1))
    watch.fire(.output(objectID: browser.objectID))
    rig.clock.set(rig.at(2))
    browser.isRunningOutput = true
    watch.set([browser])
    let ranges = rig.input.lock.withLock { rig.input.history.ranges(for: protectedPlayer) }
    #expect(ranges.map(\.reason) == [.pulse, .guardPlaying])
    #expect(ranges.allSatisfy { $0.until == nil })
    _ = await rig.finish()
}
