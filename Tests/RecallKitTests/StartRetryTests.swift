import Foundation
import RecallCore
import RecallKit
import Testing

@testable import RecallAudio
@testable import RecallScreen
@testable import RecallStorage

@MainActor
private func eventually(
    within seconds: Double = 180,
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: @MainActor () async throws -> Bool
) async throws {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if try await condition() { return }
        try await Task.sleep(for: .milliseconds(20))
    }
    if try await condition() { return }
    Issue.record("Still waiting after \(seconds) seconds", sourceLocation: sourceLocation)
    throw WaitRanOut()
}

private actor FlakySource: CaptureSource {
    nonisolated let name: String
    private var failingStarts: Set<Int>
    private(set) var starts = 0
    private(set) var running = false
    private(set) var discards = 0
    private(set) var recorded: [RecordingState] = []
    private var state = RecordingState(paused: true)
    private var holdsNextStart = false
    private var held: CheckedContinuation<Void, Never>?

    init(name: String = "Screen text", failingStarts: Set<Int>) {
        self.name = name
        self.failingStarts = failingStarts
    }

    func start() async throws {
        starts += 1
        let attempt = starts
        if holdsNextStart {
            holdsNextStart = false
            await withCheckedContinuation { held = $0 }
        }
        if failingStarts.contains(attempt) { throw CocoaError(.fileReadUnknown) }
        running = true
        note()
    }

    func stop() async { running = false }

    func discardBuffered() async { discards += 1 }

    func apply(_ state: RecordingState) async {
        self.state = state
        note()
    }

    func statusLine() async -> String { running ? "recording" : "stopped" }

    func holdNextStart() { holdsNextStart = true }

    var isStarting: Bool { held != nil }

    func releaseStart() {
        held?.resume()
        held = nil
    }

    private func note() {
        if running, state.recordsScreen { recorded.append(state) }
    }
}

@MainActor
private struct RetryRig {
    let base: LifecycleRig
    let source: FlakySource
    let live: LiveSources

    init(
        _ source: FlakySource,
        setUp: (RecordingControl) throws -> Void = { _ in }
    ) throws {
        base = try LifecycleRig(setUp: setUp)
        self.source = source
        let deadline = base.deadline
        live = LiveSources(
            sources: [AwayAwareSource(wrapping: source, gate: base.gate)],
            stopWait: { try await deadline.wait($0) },
            startRetryWait: { try await deadline.wait($0) }
        )
        base.coordinator.sources = live
    }

    var capture: String { base.coordinator.status.subsystems.capture }

    func line() async -> String { await live.statusLines().first ?? "" }

    func heldStart() async throws {
        await base.started()
        await source.holdNextStart()
        await base.deadline.fire(LiveSources.firstStartRetry)
        try await eventually { await source.isStarting }
        #expect(await source.isStarting)
    }

    func settle() async throws {
        await live.discardBuffered()
        await base.coordinator.idle()
    }
}

@MainActor
@Test func aSourceThatFailsToStartAfterWakeIsBackByTheNextUnlock() async throws {
    let rig = try LifecycleRig()
    let source = FlakySource(failingStarts: [2])
    rig.coordinator.sources = LiveSources(
        sources: [AwayAwareSource(wrapping: source, gate: rig.gate)]
    )
    await rig.started()
    await rig.send(.sleep)
    await rig.send(.wake)
    await rig.send(.lock)
    await rig.send(.unlock)
    #expect(await source.running)
    #expect(await source.starts == 3)
    await rig.finish()
}

@MainActor
@Test func aFailedStartIsTriedAgainByItselfAndStatusIsHonestUntilItWorks() async throws {
    let rig = try RetryRig(FlakySource(failingStarts: [2, 3]))
    await rig.base.started()
    #expect(rig.capture == "recording")
    await rig.base.send(.sleep)

    var seen: [String] = []
    rig.base.coordinator.onChange = { seen.append($0.subsystems.capture) }
    await rig.base.send(.wake)
    #expect(rig.capture == "not recording")
    #expect(await rig.line().hasPrefix("Screen text: failed to start: "))
    #expect(await rig.line().hasSuffix(", trying again in 2 s"))

    await rig.base.deadline.fire(2)
    try await eventually { await rig.line().hasSuffix(", trying again in 4 s") }
    #expect(await rig.line().hasSuffix(", trying again in 4 s"))
    await rig.base.coordinator.idle()
    #expect(!seen.contains("recording"))

    await rig.base.deadline.fire(4)
    try await eventually { rig.capture == "recording" }
    #expect(rig.capture == "recording")
    #expect(await rig.source.running)
    #expect(await rig.source.starts == 4)
    #expect(await rig.line() == "Screen text: recording")
    #expect(rig.base.deadline.pending.isEmpty)
    await rig.base.finish()
}

@MainActor
@Test func aSourceThatKeepsFailingIsTriedMoreAndMoreRarely() async throws {
    let rig = try RetryRig(FlakySource(failingStarts: Set(1...50)))
    await rig.base.started()

    for (index, wait) in [2.0, 4, 8, 16, 32, 60, 60, 60].enumerated() {
        try await eventually { rig.base.deadline.pending == [wait] }
        #expect(rig.base.deadline.pending == [wait])
        #expect(await rig.source.starts == index + 1)
        await rig.base.deadline.fire(wait)
    }
    try await eventually { await rig.source.starts == 9 }
    #expect(await rig.source.starts == 9)
    #expect(await rig.source.recorded.isEmpty)
    await rig.base.finish()
}

@MainActor
@Test func otherChangesDoNotBringARetryForward() async throws {
    let rig = try RetryRig(FlakySource(failingStarts: Set(1...50)))
    await rig.base.started()

    for turn in 0..<20 {
        try rig.base.control.update { $0.callMode = turn.isMultiple(of: 2) }
        await rig.live.apply(rig.base.control.currentOrPaused())
        await rig.base.send(.displaySleep)
        await rig.base.send(.displayWake)
    }
    #expect(await rig.source.starts == 1)
    try await eventually { rig.base.deadline.pending == [2] }
    #expect(rig.base.deadline.pending == [2])
    await rig.base.finish()
}

@MainActor
@Test func aRetryThatComesDueWhilePausedWaitsForResume() async throws {
    let rig = try RetryRig(FlakySource(failingStarts: [1]))
    await rig.base.started()

    try rig.base.control.update { $0.paused = true }
    try await eventually {
        rig.base.deadline.fireAll()
        return await rig.line().hasSuffix(", trying again when recording resumes")
    }
    #expect(await rig.line().hasSuffix(", trying again when recording resumes"))
    try await Task.sleep(for: .milliseconds(1_200))
    #expect(await rig.source.starts == 1)
    #expect(rig.base.deadline.pending.isEmpty)

    try rig.base.control.update { $0.paused = false }
    try await eventually { await rig.source.running }
    #expect(await rig.source.running)
    #expect(await rig.source.starts == 2)
    await rig.base.finish()
}

@MainActor
@Test(arguments: [
    (SystemEvent.lock, SystemEvent.unlock), (.screensaverStart, .screensaverStop),
    (.sessionResign, .sessionActive),
])
func aRetryWaitsWhileTheScreenIsLockedOrTaken(leave: SystemEvent, back: SystemEvent) async throws {
    let rig = try RetryRig(FlakySource(failingStarts: [1]))
    await rig.base.started()

    await rig.base.send(leave)
    #expect(rig.base.deadline.pending.isEmpty)
    #expect(await rig.source.starts == 1)

    await rig.base.send(back)
    #expect(await rig.source.running)
    #expect(await rig.source.starts == 2)
    await rig.base.finish()
}

@MainActor
@Test func aRetryIsDroppedForSleepAndWakeStartsAfresh() async throws {
    let rig = try RetryRig(FlakySource(failingStarts: [1]))
    await rig.base.started()

    await rig.base.send(.sleep)
    #expect(!rig.base.deadline.pending.contains(2))
    #expect(await rig.source.starts == 1)

    rig.base.system.seen = SessionProbe(screenLocked: true, onConsole: true, displayAsleep: false)
    await rig.base.send(.wake)
    #expect(await rig.source.recorded.isEmpty)
    rig.base.system.seen = .unlocked
    await rig.base.send(.unlock)
    #expect(await !rig.source.recorded.isEmpty)
    #expect(await rig.source.starts == 2)
    await rig.base.finish()
}

@MainActor
@Test func stoppingEndsARetryThatIsWaiting() async throws {
    let rig = try RetryRig(FlakySource(failingStarts: [1]))
    await rig.base.started()
    try await eventually { rig.base.deadline.pending == [2] }
    #expect(rig.base.deadline.pending == [2])

    rig.base.coordinator.stopSources()
    await rig.base.coordinator.idle()
    #expect(rig.base.deadline.pending.isEmpty)
    #expect(await rig.source.starts == 1)
    #expect(rig.capture == "stopped")
    await rig.base.finish()
}

@MainActor
@Test func aPauseDuringARetryRecordsNothingUntilResume() async throws {
    let rig = try RetryRig(FlakySource(failingStarts: [1]))
    try await rig.heldStart()

    try rig.base.control.update { $0.paused = true }
    await rig.source.releaseStart()
    try await rig.settle()
    try await Task.sleep(for: .milliseconds(1_200))
    #expect(await rig.source.recorded.isEmpty)

    try rig.base.control.update { $0.paused = false }
    try await eventually { await !rig.source.recorded.isEmpty }
    #expect(await !rig.source.recorded.isEmpty)
    #expect(await rig.source.starts == 2)
    await rig.base.finish()
}

@MainActor
@Test func aLockDuringARetryRecordsNothingUntilUnlock() async throws {
    let rig = try RetryRig(FlakySource(failingStarts: [1]))
    try await rig.heldStart()

    rig.base.system.send(.lock)
    await rig.source.releaseStart()
    try await rig.settle()
    #expect(await rig.source.recorded.isEmpty)

    await rig.base.send(.unlock)
    #expect(await !rig.source.recorded.isEmpty)
    #expect(await rig.source.starts == 2)
    await rig.base.finish()
}

@MainActor
@Test(arguments: [true, false])
func sleepingOrStoppingDuringARetryRecordsNothing(sleeps: Bool) async throws {
    let rig = try RetryRig(FlakySource(failingStarts: [1]))
    try await rig.heldStart()

    if sleeps {
        rig.base.system.send(.sleep)
    } else {
        rig.base.coordinator.stopSources()
    }
    await rig.source.releaseStart()
    try await rig.settle()
    #expect(await rig.source.recorded.isEmpty)
    #expect(await !rig.source.running)
    #expect(await rig.source.starts == 2)
    #expect(!rig.base.deadline.pending.contains { $0 < 10 })
    await rig.base.finish()
}

@MainActor
@Test func whatWasTurnedOffBeforeTheRetryStaysOff() async throws {
    let rig = try RetryRig(FlakySource(failingStarts: [1])) { try $0.update { $0.callMode = true } }
    await rig.base.started()

    try rig.base.control.update {
        $0.callMode = false
        $0.visualRecordEnabled = false
    }
    await rig.base.deadline.fire(2)
    try await eventually { await !rig.source.recorded.isEmpty }
    let recorded = await rig.source.recorded
    #expect(!recorded.isEmpty)
    #expect(recorded.allSatisfy { !$0.recordsSystemAudio && !$0.recordsScreenPixels })
    await rig.base.finish()
}

@MainActor
@Test func aDeleteDuringARetryIsStillCarriedOut() async throws {
    let rig = try RetryRig(FlakySource(failingStarts: [1]))
    try await rig.heldStart()

    try rig.base.control.update { $0.discardBuffersRequestedAt = Date() }
    await rig.source.releaseStart()
    try await eventually { await rig.source.discards == 1 }
    #expect(await rig.source.discards == 1)
    #expect(await rig.source.running)
    await rig.base.finish()
}

private actor StuckReporter: StatusSource {
    nonisolated let name = "Transcription"
    private var isStuck = false
    private var held: [CheckedContinuation<Void, Never>] = []

    func stick() { isStuck = true }

    func release() {
        isStuck = false
        held.forEach { $0.resume() }
        held = []
    }

    func statusLine() async -> String {
        if isStuck { await withCheckedContinuation { held.append($0) } }
        return "fine"
    }
}

private actor StuckScreenText: CaptureSource {
    nonisolated let name = "Screen text"
    private var stopped = false
    private var held: [CheckedContinuation<Void, Never>] = []

    func start() async throws {}
    func stop() async { stopped = true }
    func apply(_ state: RecordingState) async {}

    func release() {
        stopped = false
        held.forEach { $0.resume() }
        held = []
    }

    func statusLine() async -> String {
        if stopped { await withCheckedContinuation { held.append($0) } }
        return "recording"
    }
}

@MainActor
@Test func aSlowStatusLineDoesNotHoldUpSleep() async throws {
    let rig = try LifecycleRig()
    let reporter = StuckReporter()
    let screen = StuckScreenText()
    rig.coordinator.sources = LiveSources(sources: [screen, reporter])
    await rig.started()
    await reporter.stick()
    let acknowledge = SleepAcknowledgement {}
    rig.system.send(.sleep, acknowledge: acknowledge)
    try await eventually { acknowledge.isDone }
    #expect(acknowledge.isDone)
    #expect(rig.coordinator.status.subsystems.capture == "asleep")
    await reporter.release()
    await screen.release()
    await rig.finish()
}

@MainActor
@Test func aSourceStillStoppingAfterWakeIsNotCalledRecording() async throws {
    let rig = try LifecycleRig()
    let video = LifecycleSource(name: "Visual record")
    let deadline = rig.deadline
    rig.coordinator.sources = LiveSources(
        sources: [
            AwayAwareSource(wrapping: rig.source, gate: rig.gate),
            AwayAwareSource(wrapping: video, gate: rig.gate),
        ],
        stopWait: { try await deadline.wait($0) }
    )
    await rig.started()
    await video.holdNextStop()
    rig.system.send(.sleep)
    await video.waitUntilStopIsEntered()
    await deadline.fire(LiveSources.stopTimeout)
    await rig.coordinator.idle()
    await rig.send(.wake)
    #expect(rig.coordinator.status.subsystems.video == "not recording")
    await video.releaseStop()
    try await eventually { rig.coordinator.status.subsystems.video == "recording" }
    #expect(rig.coordinator.status.subsystems.video == "recording")
    await rig.finish()
}

private final class ReportLog: @unchecked Sendable {
    private let lock = NSLock()
    private var kinds: [String] = []

    var all: [String] { lock.withLock { kinds } }

    func add(_ report: ScreenTextSource.Report) {
        let kind =
            switch report {
            case .captured: "captured"
            case .paused: "paused"
            case .needsPermission: "needs permission"
            case .failed: "failed"
            }
        lock.withLock { kinds.append(kind) }
    }
}

@MainActor
@Test func realScreenTextComesBackAfterADatabaseReadFailsAsItStarts() async throws {
    let rig = try LifecycleRig()
    let (pipeline, store) = try makePipeline([makeSnapshot("saved after the retry")])
    try store.database.execute("PRAGMA legacy_alter_table = ON")
    try store.database.execute("ALTER TABLE moments RENAME TO moments_away")
    let reports = ReportLog()
    let gate = rig.gate
    let screen = ScreenTextSource(
        pipeline: pipeline,
        interval: 0.05,
        isTrusted: { true },
        isAway: { gate.isAway },
        onReport: { reports.add($0) }
    )
    let deadline = rig.deadline
    let live = LiveSources(
        sources: [AwayAwareSource(wrapping: screen, gate: gate)],
        startRetryWait: { try await deadline.wait($0) }
    )
    rig.coordinator.sources = live
    await rig.started()

    #expect(reports.all == ["failed"])
    #expect(rig.coordinator.status.subsystems.capture == "not recording")

    try store.database.execute("ALTER TABLE moments_away RENAME TO moments")
    #expect(try store.count() == 0)
    await deadline.fire(2)
    try await eventually { try store.count() == 1 }
    #expect(try store.count() == 1)
    #expect(reports.all.first(where: { $0 != "failed" }) != nil)
    try await eventually { rig.coordinator.status.subsystems.capture == "recording" }
    #expect(rig.coordinator.status.subsystems.capture == "recording")
    await rig.finish()
}

private final class BusyInput: AudioInput, @unchecked Sendable {
    private let lock = NSLock()
    private var failuresLeft = 1

    func permission() -> AudioPermission { .granted }

    func start(
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        let fails = lock.withLock {
            defer { failuresLeft = max(0, failuresLeft - 1) }
            return failuresLeft > 0
        }
        if fails { throw CocoaError(.fileReadUnknown) }
    }

    func stop() async {}
}

private actor BusyDisplay: FrameSource {
    private var failuresLeft = 1

    func start(
        settings: FrameSourceSettings,
        onFrame: @escaping @Sendable (ScreenFrame) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        guard failuresLeft == 0 else {
            failuresLeft -= 1
            throw CocoaError(.fileReadUnknown)
        }
    }

    func stop() async {}
}

private struct SilentHandler: AudioChunkHandler {
    func handle(_ chunk: AudioChunk) async throws {}
}

@MainActor
@Test func microphoneSystemAudioAndVideoRetryThemselvesAndStatusSaysSo() async throws {
    let rig = try LifecycleRig { try $0.update { $0.callMode = true } }
    let folder = rig.folder
    let key = DatabaseKey.random()
    let context = CaptureContext(
        config: RecallConfig(dataDirectory: folder),
        hardware: .heavy,
        database: try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore()),
        mediaFiles: LazyMediaFiles {
            try EncryptedFileStore(
                dataDirectory: folder,
                key: key,
                playbackFolder: folder.appendingPathComponent("playback")
            )
        }
    )
    let deadline = rig.deadline
    let audio = AudioRecorder(
        context: context,
        chunkHandler: SilentHandler(),
        inputs: [.mic: BusyInput(), .system: BusyInput()],
        options: AudioRecorderOptions(streams: [.mic, .system]),
        timing: RetryTiming(wait: { try? await deadline.wait($0) }),
        workFolder: folder.appendingPathComponent("work"),
        watchesSleep: false
    )
    let video = FrameRecorder(
        context: context,
        source: BusyDisplay(),
        frontWindow: NoFrontWindowCheck(),
        segmentDuration: 300,
        now: { Date() },
        makeEncoder: nil,
        restartTiming: RestartTiming(wait: { try await deadline.wait($0) })
    )
    let live = LiveSources(sources: [audio, video])
    rig.coordinator.sources = live
    await rig.started()

    let failed = rig.coordinator.status.subsystems
    #expect(failed.audio == "mic not recording, system audio not recording")
    #expect(failed.video == "not recording")

    await deadline.fire(RestartTiming().first)
    await deadline.fire(RetryTiming.standard.afterFailure)
    try await eventually {
        rig.coordinator.sourceLinesRead(await live.statusLines(), from: live)
        await rig.coordinator.idle()
        let now = rig.coordinator.status.subsystems
        return now.video == "recording" && now.audio == "mic on, system audio on"
    }
    let back = rig.coordinator.status.subsystems
    #expect(back.audio == "mic on, system audio on")
    #expect(back.video == "recording")
    await rig.finish()
}

@Test func onlyLinesThatNameAProblemCountAsTrouble() {
    let fine = [
        "Screen text: recording, 4 moments", "Screen text: paused", "Screen text: starting",
        "Visual record: recording, 3 frames kept, 1 segments saved", "Visual record: stopped",
        "Visual record: off (text only)", "Audio: mic recording, system off, 2 clips saved",
        "Transcription: 1 failed, last: error: needs a model", "Local server: failed to start: x",
        "  stopped (detail)",
    ]
    #expect(SourceTrouble(lines: fine).isEmpty)
    #expect(SourceTrouble(lines: ["Screen text: error: disk"]) == .screenText)
    #expect(SourceTrouble(lines: ["Screen text: stop still running after 10 s"]) == .screenText)
    #expect(SourceTrouble(lines: ["Screen text: needs Accessibility permission"]) == .screenText)
    #expect(SourceTrouble(lines: ["Visual record: stopped (x), trying again in 2 s"]) == .video)
    #expect(
        SourceTrouble(lines: ["Audio: mic waiting to retry (x), system off, 0 clips saved"])
            == .microphone
    )
    #expect(
        SourceTrouble(lines: ["Audio: mic recording, system needs Screen Recording permission"])
            == .systemAudio
    )
    #expect(
        SourceTrouble(lines: ["Audio: mic not connected, system off, 0 clips saved"]) == .microphone
    )
    #expect(SourceTrouble(lines: ["Audio: system waiting to retry (x)"]) == .systemAudio)
    #expect(SourceTrouble(lines: ["Audio: failed to start: x"]) == [.microphone, .systemAudio])
}
