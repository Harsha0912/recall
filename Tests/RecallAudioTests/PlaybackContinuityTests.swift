import AppKit
import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallAudio

private let steady = ContinuousClock.now
private let origin = Date(timeIntervalSince1970: 900)
private let recall = ListedApp(processID: 40, bundleID: "com.example.recall")
private let callApp = ListedApp(processID: 41, bundleID: "com.example.call")

private final class Pieces: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [AudioSamples] = []

    func append(_ piece: AudioSamples) {
        lock.withLock { stored.append(piece) }
    }

    var all: [AudioSamples] { lock.withLock { stored } }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false

    var value: Bool {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

private final class FailingUpdates: SystemAudioSource, @unchecked Sendable {
    let base: FakeSystemAudioSource
    let fails = Flag()

    init(_ base: FakeSystemAudioSource) {
        self.base = base
    }

    func permission() -> AudioPermission { .granted }

    func listedApps(session: Int) async throws -> [ListedApp] {
        try await base.listedApps(session: session)
    }

    func start(
        session: Int,
        filter: SystemAudioFilter,
        authorized: @escaping @Sendable () -> Bool,
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        try await base.start(session: session, filter: filter, onSamples: onSamples, onStop: onStop)
    }

    func update(session: Int, filter: SystemAudioFilter) async throws {
        if fails.value { throw CocoaError(.featureUnsupported) }
        try await base.update(session: session, filter: filter)
    }

    func stop(session: Int) async {
        await base.stop(session: session)
    }

    func leavesOut(_ app: ListedApp, session: Int) -> Bool {
        base.leavesOut(app, session: session)
    }
}

private struct SystemRig {
    let clock: TestClock
    let fake: FakeSystemAudioSource
    let source: FailingUpdates
    let survey: FakeSurvey
    let input: SystemAudioInput
    let delivered = Pieces()

    init(
        listing apps: [ListedApp],
        ownApp: ListedApp?,
        clock: TestClock,
        gate: PreviewAudioGate = PreviewAudioGate()
    ) {
        let fake = FakeSystemAudioSource(apps: apps, heard: { clock.heard(at: $0) })
        let source = FailingUpdates(fake)
        let survey = FakeSurvey(AudioSilence(bundleIDs: []))
        self.clock = clock
        self.fake = fake
        self.source = source
        self.survey = survey
        input = SystemAudioInput(
            silencedApps: { await survey.answer() },
            source: source,
            runningApps: { fake.listed },
            now: { clock.instant },
            refreshInterval: nil,
            deadline: .anHour,
            sourceDeadline: .anHour,
            filterDeadline: .anHour,
            ledger: AudioHoldLedger(now: { clock.instant }, write: { _ in }),
            ownApp: ownApp,
            previews: gate
        )
    }

    func start() async throws {
        try await input.start(onSamples: { [delivered] in delivered.append($0) }, onStop: { _ in })
    }

    func play(at second: Double, seconds: Double = 1) {
        fake.push(TestAudio.syllables(seconds: seconds), startingAt: clock.wall(at: second))
    }

    func survey(at second: Double) async {
        clock.set(clock.wall(at: second))
        await input.refreshFilter()
    }

    func marks(heardFrom start: Double, before end: Double) -> [Bool] {
        delivered.all.filter {
            $0.heardAt >= steady + .seconds(start) && $0.heardAt < steady + .seconds(end)
        }.map(\.leavesOutRecall)
    }
}

@Test func onlyBuffersFromAStreamThatLeavesOutTheListedPlayerHostAreMarked() async throws {
    let rig = SystemRig(
        listing: [callApp, recall],
        ownApp: recall,
        clock: TestClock(origin, origin: steady)
    )
    try await rig.start()
    #expect(rig.fake.filters == [.leavingOut([recall.processID])])
    rig.play(at: 0.5)
    await rig.survey(at: 3)
    let marks = rig.marks(heardFrom: 0, before: 3)
    #expect(marks.count == 10)
    #expect(marks.allSatisfy { $0 })
    await rig.input.stop()
}

@Test(arguments: [
    nil,
    ListedApp(processID: 42, bundleID: recall.bundleID),
    ListedApp(processID: recall.processID, bundleID: "com.example.recall.cli"),
])
func noProvenPlayerHostMeansNoSelfExclusionAndNoMarks(ownApp: ListedApp?) async throws {
    let rig = SystemRig(
        listing: [callApp, recall],
        ownApp: ownApp,
        clock: TestClock(origin, origin: steady)
    )
    try await rig.start()
    #expect(rig.fake.filters == [.leavingOut([])])
    rig.play(at: 0.5)
    await rig.survey(at: 3)
    let marks = rig.marks(heardFrom: 0, before: 3)
    #expect(marks.count == 10)
    #expect(!marks.contains(true))
    await rig.input.stop()
}

@Test func aPlayerHostListedAfterStartupIsMarkedOnlyAfterTheFilterSettles() async throws {
    let clock = TestClock(origin, origin: steady)
    let gate = PreviewAudioGate(clock: { clock.instant })
    let rig = SystemRig(listing: [callApp], ownApp: recall, clock: clock, gate: gate)
    try await rig.start()
    rig.play(at: 0.5)
    await rig.survey(at: 2)
    rig.fake.setApps([callApp, recall])
    await rig.survey(at: 3)
    #expect(rig.fake.filters == [.leavingOut([]), .leavingOut([recall.processID])])
    #expect(gate.plan(recording: [.system]).pausing.contains(.system))
    clock.set(origin + 5)
    #expect(!gate.plan(recording: [.system]).pausing.contains(.system))
    rig.play(at: 3.5)
    rig.play(at: 5.5)
    await rig.survey(at: 8)
    #expect(rig.marks(heardFrom: 0, before: 2) == Array(repeating: false, count: 10))
    #expect(rig.marks(heardFrom: 2, before: 5).isEmpty)
    #expect(rig.marks(heardFrom: 5, before: 8) == Array(repeating: true, count: 10))
    await rig.input.stop()
}

@Test func losingThePlayerHostFromTheFilterStopsMarkingFromThatUpdate() async throws {
    let clock = TestClock(origin, origin: steady)
    let gate = PreviewAudioGate(clock: { clock.instant })
    let rig = SystemRig(listing: [callApp, recall], ownApp: recall, clock: clock, gate: gate)
    try await rig.start()
    #expect(!gate.plan(recording: [.system]).pausing.contains(.system))
    rig.play(at: 0.5)
    await rig.survey(at: 2)
    rig.play(at: 2.5)
    rig.fake.setApps([callApp])
    await rig.survey(at: 4)
    #expect(gate.plan(recording: [.system]).pausing.contains(.system))
    #expect(rig.fake.filters.last == .leavingOut([]))
    rig.play(at: 4.5)
    await rig.survey(at: 6)
    #expect(rig.marks(heardFrom: 0, before: 4) == Array(repeating: true, count: 20))
    #expect(rig.marks(heardFrom: 4, before: 6) == Array(repeating: false, count: 10))
    await rig.input.stop()
}

@Test func aFailedFilterUpdateNeverLeavesAMarkBehind() async throws {
    let rig = SystemRig(
        listing: [callApp, recall],
        ownApp: recall,
        clock: TestClock(origin, origin: steady)
    )
    try await rig.start()
    rig.play(at: 0.5)
    await rig.survey(at: 2)
    #expect(rig.marks(heardFrom: 0, before: 2).allSatisfy { $0 })
    rig.source.fails.value = true
    rig.survey.set(AudioSilence(bundleIDs: [callApp.bundleID]))
    await rig.survey(at: 3)
    rig.play(at: 3.5)
    await rig.survey(at: 6)
    #expect(!rig.marks(heardFrom: 2, before: 6).contains(true))
    await rig.input.stop()
}

private struct Rig {
    let context: CaptureContext
    let queue: ChunkQueue
    let recorder: StreamRecorder

    init(
        _ stream: AudioStream,
        input: any AudioInput,
        gate: PreviewAudioGate,
        timing: RetryTiming = .standard,
        isAway: @escaping @Sendable () -> Bool = { false }
    ) throws {
        context = try makeTestContext()
        queue = ChunkQueue(handler: CollectingHandler())
        recorder = StreamRecorder(
            input: input,
            saver: AudioSegmentSaver(
                database: context.database,
                mediaFiles: context.mediaFiles,
                workFolder: context.dataDirectory.appendingPathComponent("work")
            ),
            chunker: AudioChunker(stream: stream),
            timing: timing,
            previews: gate,
            isAway: isAway
        )
    }

    func start() async {
        await recorder.turnOn(sendingTo: queue)
    }

    func saved() async throws -> [AudioSegment] {
        await recorder.turnOff(keepingOpenChunk: true)
        queue.finish()
        await queue.waitUntilDone()
        defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
        return try context.database.audioSegments.segments(from: .distantPast, to: .distantFuture)
    }
}

private func confirmedPlayback(on gate: PreviewAudioGate) -> PreviewAudioGate.Playback? {
    let plan = gate.plan(recording: [.mic, .system])
    guard
        case .playing(let playback) = gate.start(
            confirmed: plan,
            recording: [.mic, .system],
            { true }
        )
    else { return nil }
    return playback
}

@Test(arguments: [true, false])
func systemAudioKeepsRecordingThroughPlaybackOnlyWhenRecallIsLeftOut(hosted: Bool) async throws {
    let clock = TestClock(origin, origin: steady)
    let gate = PreviewAudioGate(clock: { clock.instant })
    let systemRig = SystemRig(
        listing: [callApp, recall],
        ownApp: hosted ? recall : nil,
        clock: clock,
        gate: gate
    )
    let micInput = FakeAudioInput(heard: { clock.heard(at: $0) })
    let mic = try Rig(.mic, input: micInput, gate: gate)
    let system = try Rig(.system, input: systemRig.input, gate: gate)
    await mic.start()
    await system.start()
    systemRig.play(at: 0.5)
    await systemRig.survey(at: 2)
    clock.set(origin + 3)
    #expect(gate.plan(recording: [.mic, .system]).pausing == (hosted ? [.mic] : [.mic, .system]))
    var playback = confirmedPlayback(on: gate)
    #expect(playback != nil)
    micInput.push(TestAudio.syllables(seconds: 4), startingAt: origin + 3.5)
    systemRig.play(at: 3.5, seconds: 4)
    await systemRig.survey(at: 9)
    #expect(playback != nil)
    playback = nil
    micInput.push(TestAudio.syllables(seconds: 4), startingAt: origin + 11)
    #expect(try await mic.saved().map(\.startedAt) == [origin + 11])
    let kept = try await system.saved().contains {
        $0.startedAt <= origin + 3.6 && $0.endedAt >= origin + 7.4
    }
    #expect(kept == hosted)
}

@Test func awayStillDropsSystemAudioThatKeepsRecordingDuringPlayback() async throws {
    let clock = TestClock(origin, origin: steady)
    let away = Flag()
    let gate = PreviewAudioGate(clock: { clock.instant })
    let systemRig = SystemRig(listing: [callApp, recall], ownApp: recall, clock: clock, gate: gate)
    let system = try Rig(.system, input: systemRig.input, gate: gate, isAway: { away.value })
    await system.start()
    systemRig.play(at: 0.5)
    await systemRig.survey(at: 2)
    let playback = confirmedPlayback(on: gate)
    away.value = true
    systemRig.play(at: 2.5, seconds: 4)
    await systemRig.survey(at: 8)
    #expect(playback != nil)
    #expect(try await system.saved().allSatisfy { $0.endedAt <= origin + 2 })
}

@Test func anInputRestartDuringPlaybackStaysGated() async throws {
    let clock = TestClock(origin, origin: steady)
    let gate = PreviewAudioGate(clock: { clock.instant })
    let input = FakeAudioInput()
    let mic = try Rig(.mic, input: input, gate: gate, timing: .fast)
    await mic.start()
    var playback = confirmedPlayback(on: gate)
    #expect(playback != nil)
    input.interrupt()
    await input.started(times: 2)
    input.push(
        TestAudio.syllables(seconds: 4),
        startingAt: origin + 1,
        heardAt: steady + .seconds(1)
    )
    #expect(playback != nil)
    clock.set(origin + 5)
    playback = nil
    input.push(
        TestAudio.syllables(seconds: 4),
        startingAt: origin + 6,
        heardAt: steady + .seconds(6)
    )
    #expect(try await mic.saved().map(\.startedAt) == [origin + 6])
}

@Test func onlyTheBundlesOwnAppExecutableCountsAsThePlayerHost() {
    let contents = URL(fileURLWithPath: "/Applications/Recall.app/Contents/MacOS")
    let app = contents.appendingPathComponent("RecallApp")
    let cli = contents.appendingPathComponent("recall")
    func host(
        _ bundleID: String?,
        _ policy: NSApplication.ActivationPolicy,
        _ executable: URL?
    ) -> ListedApp? {
        ListedApp.playerHost(
            processID: 40,
            bundleID: bundleID,
            policy: policy,
            executable: executable,
            bundleExecutable: app
        )
    }
    #expect(host(recall.bundleID, .accessory, app) == recall)
    #expect(host(recall.bundleID, .regular, app) == recall)
    #expect(host(recall.bundleID, .accessory, cli) == nil)
    #expect(host(recall.bundleID, .prohibited, app) == nil)
    #expect(host(nil, .accessory, app) == nil)
    #expect(host(recall.bundleID, .accessory, nil) == nil)
}

@Test func aListingThatChangesBeforeTheFilterIsAppliedLeavesNoMark() async throws {
    let clock = TestClock(origin, origin: steady)
    let gate = PreviewAudioGate(clock: { clock.instant })
    let rig = SystemRig(listing: [callApp], ownApp: recall, clock: clock, gate: gate)
    try await rig.start()
    rig.fake.setApps([callApp, recall])
    rig.survey.onNextAnswer { [fake = rig.fake] in fake.setApps([callApp]) }
    await rig.survey(at: 2)
    #expect(rig.fake.filters.last == .leavingOut([recall.processID]))
    rig.play(at: 4.5)
    await rig.survey(at: 6)
    #expect(rig.marks(heardFrom: 4, before: 6) == Array(repeating: false, count: 10))
    clock.set(origin + 10)
    #expect(gate.plan(recording: [.system]).pausing.contains(.system))
    await rig.input.stop()
}

@Test func stoppingTheSystemStreamWithdrawsTheClaimAtOnce() async throws {
    let clock = TestClock(origin, origin: steady)
    let gate = PreviewAudioGate(clock: { clock.instant })
    let rig = SystemRig(listing: [callApp, recall], ownApp: recall, clock: clock, gate: gate)
    try await rig.start()
    #expect(gate.plan(recording: [.system]).pausing == [.mic])
    await rig.input.stop()
    #expect(gate.plan(recording: [.system]).pausing == [.mic, .system])
}
