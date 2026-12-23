import Foundation
import RecallCore
import RecallProcessTestSupport
import RecallTestSupport
import Testing

@testable import RecallAudio
@testable import RecallKit

private actor LateMessages: CaptureSource {
    nonisolated let name: String
    private let inner: AwayAwareSource
    private var holdsNext = false
    private var held: CheckedContinuation<Void, Never>?
    private(set) var hasLanded = false

    init(_ inner: AwayAwareSource) {
        self.inner = inner
        name = inner.name
    }

    var isHolding: Bool { held != nil }

    func holdNext() { holdsNext = true }

    func deliver() {
        held?.resume()
        held = nil
    }

    func start() async throws { try await inner.start() }
    func stop() async { await inner.stop() }
    func apply(_ state: RecordingState) async { await inner.apply(state) }

    func apply(_ state: RecordingState, order: Int) async {
        guard holdsNext else {
            await inner.apply(state, order: order)
            return
        }
        holdsNext = false
        await withCheckedContinuation { held = $0 }
        await inner.apply(state, order: order)
        hasLanded = true
    }

    func discardBuffered() async { await inner.discardBuffered() }
    func statusLine() async -> String { await inner.statusLine() }
    func statusDetails() async -> [String] { await inner.statusDetails() }
}

private struct LateRig {
    let audio: AudioRig
    let source: LateMessages
    let live: LiveSources

    init(_ stream: AudioStream) async throws {
        audio = try AudioRig(stream, holdsStart: true)
        source = LateMessages(audio.source)
        live = LiveSources(
            sources: [source],
            stopWait: { _ in try await Task.sleep(for: .milliseconds(500)) },
            answerWait: { _ in try await Task.sleep(for: .seconds(3)) }
        )
        await live.start(control: audio.control)
        try #require(await live.statusLines() == ["Audio: not answering after 10 s"])
    }

    func holdNextChange() async throws {
        await source.holdNext()
        await live.follow(audio.control)
        try await waitUntil { await source.isHolding }
        try #require(await source.isHolding)
    }

    func finishTheLateStart() async throws {
        audio.input.release()
        try await waitUntil {
            await live.statusLines().first?.contains("not answering") == false
        }
        try #require(await live.statusLines().first?.contains("not answering") == false)
    }

    func deliverTheLateMessage() async throws {
        await source.deliver()
        try await waitUntil { await source.hasLanded }
        try #require(await source.hasLanded)
    }

    func end() async {
        await live.stop()
        await live.lateStopsFinished()
        #expect(!audio.input.isOn)
        #expect(audio.input.mostOpenAtOnce == 1)
    }
}

@Suite(.serialized, .timeLimit(.minutes(4))) struct LateChangeTests {
    enum Newer: CaseIterable, Sendable { case pause, lock, callModeOff }

    @Test(arguments: [AudioStream.mic, .system])
    func aPauseThatArrivesAfterTheResumeDoesNotLeaveSoundOff(stream: AudioStream) async throws {
        let rig = try await LateRig(stream)
        try rig.audio.control.update { $0.paused = true }
        try await rig.holdNextChange()
        try rig.audio.control.update { $0.paused = false }
        await rig.live.follow(rig.audio.control)
        try await rig.finishTheLateStart()
        try await waitUntil { rig.audio.input.isOn }
        #expect(rig.audio.input.isOn)
        try await Task.sleep(for: .seconds(2))

        try await rig.deliverTheLateMessage()
        try await waitUntil { rig.audio.input.stopCount >= 1 && rig.audio.input.isOn }
        #expect(rig.audio.input.stopCount >= 1)
        try await Task.sleep(for: .seconds(1))
        #expect(rig.audio.input.isOn)
        await rig.end()
    }

    @Test(
        arguments: [
            (AudioStream.mic, Newer.pause), (.mic, .lock),
            (.system, .pause), (.system, .lock), (.system, .callModeOff),
        ]
    )
    func anOldChangeNeverTurnsSoundBackOn(stream: AudioStream, newer: Newer) async throws {
        let rig = try await LateRig(stream)
        try await rig.holdNextChange()
        switch newer {
        case .pause: try rig.audio.control.update { $0.paused = true }
        case .lock: rig.audio.gate.set(.screenLocked, active: true)
        case .callModeOff: try rig.audio.control.update { $0.callMode = false }
        }
        await rig.live.follow(rig.audio.control)
        try await rig.finishTheLateStart()
        try await waitUntil { !rig.audio.input.isOn }
        #expect(!rig.audio.input.isOn)
        let starts = rig.audio.input.startCount

        try await rig.deliverTheLateMessage()
        try await Task.sleep(for: .seconds(1))
        #expect(rig.audio.input.startCount == starts)
        #expect(!rig.audio.input.isOn)
        rig.audio.input.speak(seconds: 40)
        try await Task.sleep(for: .milliseconds(500))
        #expect(try rig.audio.saved() == 0)
        await rig.end()
    }

    @Test(arguments: [AudioStream.mic, .system])
    func theSoundRecorderIgnoresAnOldChangeButNeverAnOldPause(stream: AudioStream) async throws {
        let rig = try AudioRig(stream)
        let recording = RecordingState(callMode: true)
        let paused = RecordingState(paused: true, callMode: true)
        await rig.recorder.apply(recording, order: 1)
        try await rig.recorder.start()
        #expect(rig.input.isOn)

        await rig.recorder.apply(paused, order: 3)
        #expect(!rig.input.isOn)
        await rig.recorder.apply(recording, order: 2)
        #expect(!rig.input.isOn)
        #expect(rig.input.startCount == 1)

        await rig.recorder.apply(recording, order: 5)
        #expect(rig.input.isOn)
        await rig.recorder.apply(paused, order: 4)
        #expect(!rig.input.isOn)
        await rig.recorder.apply(recording, order: 5)
        #expect(rig.input.isOn)

        var away = recording
        away.isAway = true
        await rig.recorder.apply(away, order: 7)
        await rig.recorder.apply(recording, order: 6)
        #expect(!rig.input.isOn)
        await rig.recorder.stop()
    }

    @Test func aSwitchTurnedOffWhileAnotherRecorderHoldsTheLineStaysOff() async throws {
        let control = RecordingControl(dataDirectory: temporaryFolder())
        try control.write(RecordingState(visualRecordEnabled: false))
        let slow = HeldRecorder()
        let screen = HeldRecorder()
        let live = LiveSources(sources: [slow, screen])
        await live.start(control: control)
        await slow.holdNextChange()
        try control.update { $0.visualRecordEnabled = true }
        let following = Task { await live.follow(control) }
        try await waitUntil { await slow.isHolding }
        try #require(await slow.isHolding)

        try control.update { $0.visualRecordEnabled = false }
        await slow.release()
        await following.value
        await live.follow(control)
        #expect(await screen.states.last?.visualRecordEnabled == false)
        #expect(await screen.states.allSatisfy { !$0.visualRecordEnabled })
        await live.stop()
    }

    @Test func aPauseWhileARetryIsBeingCheckedIsNotFollowedByAnOldResume() async throws {
        let control = RecordingControl(dataDirectory: temporaryFolder())
        try control.write(RecordingState())
        let source = HeldRecorder(failsFirstStart: true)
        let live = LiveSources(
            sources: [source],
            startRetryWait: { _ in try await Task.sleep(for: .milliseconds(50)) }
        )
        await source.holdSecondCheck()
        await live.start(control: control)
        try await waitUntil { await source.isHolding }
        try #require(await source.isHolding)
        try control.update { $0.paused = true }
        await source.release()
        await live.follow(control)
        let states = await source.states
        #expect(states.first?.paused == false)
        #expect(states.dropFirst().allSatisfy { $0.paused })
        await live.stop()
    }

    @Test func anOldUnlockedChangeStaysOffBehindALock() async {
        let gate = AwayGate()
        let recorder = OrderedRecorder()
        let source = AwayAwareSource(wrapping: recorder, gate: gate)
        let recording = RecordingState(callMode: true)
        let paused = RecordingState(paused: true, callMode: true)

        await source.apply(paused, order: 2)
        await source.apply(recording, order: 1)
        #expect(await recorder.states == [paused])
        #expect(await recorder.orders == [2])

        gate.set(.screenLocked, active: true)
        await source.apply(recording, order: 3)
        #expect(await recorder.states.last?.isStopped == true)
        await source.apply(paused, order: 1)
        #expect(await recorder.states.last?.paused == true)
        #expect(await recorder.orders == [2, 3, 1])
    }
}

private actor HeldRecorder: CaptureSource {
    nonisolated let name = "Recorder"
    private(set) var states: [RecordingState] = []
    private var failsStart: Bool
    private var holdsChange = false
    private var holdsCheck = false
    private var checks = 0
    private var held: CheckedContinuation<Void, Never>?

    init(failsFirstStart: Bool = false) { failsStart = failsFirstStart }

    var isHolding: Bool { held != nil }

    func holdNextChange() { holdsChange = true }
    func holdSecondCheck() { holdsCheck = true }

    func release() {
        held?.resume()
        held = nil
    }

    func start() async throws {
        defer { failsStart = false }
        if failsStart { throw CocoaError(.fileReadUnknown) }
    }

    func stop() async {}

    func apply(_ state: RecordingState) async {
        states.append(state)
        guard holdsChange else { return }
        holdsChange = false
        await withCheckedContinuation { held = $0 }
    }

    func mayStartAgain(_ state: RecordingState) async -> Bool {
        checks += 1
        if holdsCheck, checks == 2 { await withCheckedContinuation { held = $0 } }
        return !state.isStopped
    }

    func statusLine() async -> String { "fine" }
}

private actor OrderedRecorder: CaptureSource {
    nonisolated let name = "Recorder"
    private(set) var states: [RecordingState] = []
    private(set) var orders: [Int] = []

    func start() async throws {}
    func stop() async {}
    func apply(_ state: RecordingState) async { states.append(state) }

    func apply(_ state: RecordingState, order: Int) async {
        orders.append(order)
        await apply(state)
    }

    func statusLine() async -> String { "fine" }
}
