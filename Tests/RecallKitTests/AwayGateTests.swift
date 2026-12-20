import Foundation
import RecallCore
import RecallKit
import Testing

private actor SwitchRecorder: CaptureSource {
    nonisolated let name = "Recorder"
    private(set) var applied: [RecordingState] = []

    func start() async throws {}
    func stop() async {}
    func apply(_ state: RecordingState) async { applied.append(state) }
    func statusLine() async -> String { "fine" }
}

@Test func overlappingReasonsKeepTheMacAwayUntilTheLastOneEnds() {
    let gate = AwayGate()
    #expect(gate.set(.screensaver, active: true))
    #expect(!gate.set(.screenLocked, active: true))
    #expect(!gate.set(.screensaver, active: false))
    #expect(gate.isAway)
    #expect(gate.activeReasons == [.screenLocked])
    #expect(gate.set(.screenLocked, active: false))
    #expect(!gate.isAway)
}

@Test func audioEpochChangesOnRapidUnlockAndIgnoresDisplaySleep() throws {
    let gate = AwayGate()
    let original = try #require(gate.audioEpoch)
    gate.set(.displayAsleep, active: true)
    #expect(gate.audioEpoch == original)
    gate.set(.screenLocked, active: true)
    gate.set(.screensaver, active: true)
    gate.set(.screenLocked, active: false)
    #expect(gate.audioEpoch == nil)
    gate.set(.screensaver, active: false)
    let resumed = try #require(gate.audioEpoch)
    #expect(resumed != original)
    #expect(!gate.stopsAudio)
    gate.set(.displayAsleep, active: false)
    #expect(gate.audioEpoch == resumed)
}

@Test func whileAwayRecordersStopAndTheirSwitchesStay() async {
    let gate = AwayGate()
    let recorder = SwitchRecorder()
    let source = AwayAwareSource(wrapping: recorder, gate: gate)
    let saved = RecordingState(paused: false, callMode: true, visualRecordEnabled: false)

    gate.set(.screenLocked, active: true)
    await source.apply(saved)
    gate.set(.screenLocked, active: false)
    await source.apply(saved)

    var away = saved
    away.isAway = true
    away.screenAway = true
    let applied = await recorder.applied
    #expect(applied == [away, saved])
    #expect(applied.map(\.isStopped) == [true, false])
    #expect(applied.map(\.paused) == [false, false])
    #expect(source.name == "Recorder")
}

@Test func unlockingNeverResumesAPauseTheUserChose() async {
    let gate = AwayGate()
    let recorder = SwitchRecorder()
    let source = AwayAwareSource(wrapping: recorder, gate: gate)

    gate.set(.screenLocked, active: true)
    gate.set(.screenLocked, active: false)
    await source.apply(RecordingState(paused: true))

    #expect(await recorder.applied.map(\.paused) == [true])
}

private actor DetailedSource: CaptureSource {
    nonisolated let name = "Detailed"

    func start() async throws {}
    func stop() async {}
    func apply(_ state: RecordingState) async {}
    func statusLine() async -> String { "silenced" }
    func statusDetails() async -> [String] { ["Browser: 1 window in doubt"] }
}

@Test func theAwayWrapperPassesOnItsSourcesStatusDetails() async {
    let source = AwayAwareSource(wrapping: DetailedSource(), gate: AwayGate())
    #expect(await source.statusDetails() == ["Browser: 1 window in doubt"])
}
