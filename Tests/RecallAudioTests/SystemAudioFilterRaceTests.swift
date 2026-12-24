import AVFoundation
import Foundation
import RecallCore
import RecallProcessTestSupport
import Testing

@testable import RecallAudio

private let call = ListedApp(processID: 10, bundleID: "com.example.call")
private let excluded = ListedApp(processID: 20, bundleID: "com.example.excluded")
private let guarded = PlaybackSilence(
    processID: 30,
    bundleID: "com.example.guarded",
    name: "Guarded",
    situation: "has an unreadable window",
    fallback: "unreadable window"
)
private let allowedLevel: Float = 0.125
private let privateLevel: Float = 0.5

private func process(playing: Bool) -> AudioProcess {
    AudioProcess(
        objectID: 7,
        processID: guarded.processID,
        bundleID: guarded.bundleID,
        isRunningOutput: playing
    )
}

private struct Signal: Sendable {
    private let pair = AsyncStream<Bool>.makeStream()

    func send() {
        pair.continuation.yield(true)
        pair.continuation.finish()
    }

    func wait() async {
        let timeout = DispatchWorkItem { [pair] in
            pair.continuation.yield(false)
            pair.continuation.finish()
        }
        DispatchQueue.global()
            .asyncAfter(deadline: .now() + .seconds(longestWait), execute: timeout)
        defer { timeout.cancel() }
        for await signaled in pair.stream {
            if !signaled { Issue.record("Timed out waiting for a synthetic filter event") }
            break
        }
    }
}

private actor DelayedFilterSource: SystemAudioSource {
    let entered = Signal()
    let resume = Signal()
    private let failAt: Int?
    private(set) var maximumConcurrent = 0
    private var active = 0
    private let clock: TestClock
    private var stream: FakeSystemAudioSource?
    private var starting: (@Sendable () -> Void)?
    private(set) var stopCallback: (@Sendable (String) -> Void)?

    func onStart(_ action: @escaping @Sendable () -> Void) {
        starting = action
    }

    private(set) var updates = 0
    private(set) var callback: (@Sendable (AudioSamples) -> Void)?

    init(clock: TestClock, failAt: Int?) {
        self.failAt = failAt
        self.clock = clock
    }

    nonisolated func permission() -> AudioPermission { .granted }

    private var listings = AudioSourceListings<[ListedApp]>()
    private var pendingList: (Signal, Signal, Bool)?

    func pauseNextList(entered: Signal, resume: Signal, beforeRegistration: Bool) {
        pendingList = (entered, resume, beforeRegistration)
    }

    func listedApps(session: Int) async throws -> [ListedApp] {
        let pause = pendingList
        pendingList = nil
        if case let (entered, resume, true)? = pause {
            entered.send()
            await resume.wait()
        }
        let request = try listings.register(session: session)
        if case let (entered, resume, false)? = pause {
            entered.send()
            await resume.wait()
        }
        let apps = [call, excluded]
        try listings.publish(apps, request: request, session: session)
        return apps
    }

    func start(
        session: Int,
        filter: SystemAudioFilter,
        authorized: @escaping @Sendable () -> Bool,
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        try listings.check(session: session)
        guard let apps = listings.content else { throw CancellationError() }
        let next = FakeSystemAudioSource(
            apps: apps,
            heard: { [clock] in clock.heard(at: $0) }
        )
        stream = next
        callback = onSamples
        stopCallback = onStop
        starting?()
        starting = nil
        try await next.start(
            session: session,
            filter: filter,
            onSamples: onSamples,
            onStop: onStop
        )
    }

    func update(session: Int, filter: SystemAudioFilter) async throws {
        try listings.check(session: session)
        guard let stream else { return }
        updates += 1
        active += 1
        defer { active -= 1 }
        maximumConcurrent = max(maximumConcurrent, active)
        let index = updates
        if index == 1 {
            entered.send()
            await withCheckedContinuation { continuation in
                Task {
                    await resume.wait()
                    continuation.resume()
                }
            }
        }
        if index == failAt { throw CocoaError(.featureUnsupported) }
        try await stream.update(session: session, filter: filter)
    }

    func stop(session: Int) async {
        guard listings.reset(to: session) else { return }
        let previous = stream
        stream = nil
        callback = nil
        stopCallback = nil
        await previous?.stop(session: session)
    }

    var current: SystemAudioFilter? { stream?.filters.last }

    func emit(_ sounds: [Int32: Float]) {
        stream?.play(sounds, seconds: 0.1, from: clock.now)
    }
}

private final class DeliveredSamples: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Float] = []

    func append(_ piece: AudioSamples) {
        lock.withLock { values.append(contentsOf: piece.samples) }
    }

    var samples: [Float] { lock.withLock { values } }
}

private struct FilterRace {
    let clock: TestClock
    let source: DelayedFilterSource
    let watch: FakeOutputWatch
    let survey: FakeSurvey
    let input: SystemAudioInput
    let output = DeliveredSamples()
    let cleanSurvey = Signal()

    init(playing: Bool = false, failAt: Int? = nil) {
        let clock = TestClock(Date(timeIntervalSinceReferenceDate: 800_000_000))
        let source = DelayedFilterSource(clock: clock, failAt: failAt)
        let watch = FakeOutputWatch([process(playing: playing)])
        let survey = FakeSurvey(AudioSilence(bundleIDs: [], whilePlaying: [guarded]))
        self.clock = clock
        self.source = source
        self.watch = watch
        self.survey = survey
        input = SystemAudioInput(
            silencedApps: { await survey.answer() },
            source: source,
            runningApps: { [call, excluded] },
            now: { clock.instant },
            refreshInterval: nil,
            deadline: SurveyDeadline(sleep: { _ in await Signal().wait() }),
            sourceDeadline: .anHour,
            filterDeadline: .anHour,
            waitForBlockedUpdate: { try? await Task.sleep(for: .seconds(3_600)) },
            outputWatch: watch,
            ledger: AudioHoldLedger(now: { clock.instant }, write: { _ in }),
            logSurvey: { [cleanSurvey] line in
                if line.contains("clean survey") { cleanSurvey.send() }
            }
        )
    }

    func start(onStop: @escaping @Sendable (String) -> Void = { _ in }) async throws {
        try await input.start(onSamples: { [output] in output.append($0) }, onStop: onStop)
    }

    func at(_ second: Double) {
        clock.set(clock.wall(at: second))
    }

    func checkRecovery() async {
        at(10)
        await input.refreshFilter()
        at(11)
        await source.emit([call.processID: allowedLevel, excluded.processID: privateLevel])
        at(12)
        await input.refreshFilter()
        await input.stop()
        let delivered = output.samples
        let allowed = delivered.filter { $0 == allowedLevel }.count
        let unexpected = delivered.filter { $0 != allowedLevel && $0 != 0 }.count
        #expect(unexpected == 0)
        #expect(allowed == AudioChunk.transcriptionSampleRate / 10)
    }
}

@Suite(.timeLimit(.minutes(10))) struct SystemAudioFilterRaceTests {
    @Test(arguments: [false, true])
    func recoveryReleasesOnlyPacketsCoveredByTheSurvey(playbackReturns: Bool) async throws {
        let rig = FilterRace(playing: true)
        rig.survey.set(AudioSilence(bundleIDs: [excluded.bundleID], whilePlaying: [guarded]))
        try await rig.start()
        #expect(await rig.source.current == .hearingNothing)
        rig.source.resume.send()
        rig.at(0.75)
        rig.watch.set([process(playing: false)])
        rig.at(1)
        await rig.input.refreshFilter()
        let sounds = [call.processID: allowedLevel, excluded.processID: privateLevel]
        rig.at(1.125)
        await rig.source.emit(sounds)
        rig.at(1.25)
        #expect(rig.output.samples.isEmpty)
        let callback = try #require(await rig.source.callback)
        let count = AudioChunk.transcriptionSampleRate / 10
        rig.survey.onNextAnswer {
            rig.at(1.375)
            callback(
                AudioSamples(
                    samples: Array(repeating: allowedLevel / 2, count: count),
                    startedAt: rig.clock.wall(at: 1.25),
                    heardAt: rig.clock.heard(at: rig.clock.wall(at: 1.25))
                )
            )
        }
        await rig.input.refreshFilter()
        let first = Array(repeating: allowedLevel, count: count)
        #expect(rig.output.samples == first)
        rig.at(1.5)
        if playbackReturns { rig.watch.set([process(playing: true)]) }
        await rig.input.refreshFilter()
        await rig.input.stop()
        let next = playbackReturns ? [] : Array(repeating: allowedLevel / 2, count: count)
        #expect(rig.output.samples == first + next)
    }

    @Test(arguments: [false, true], [false, true])
    func quietSurveyDoesNotClearLaterAudio(restart: Bool, latePlayback: Bool) async throws {
        let rig = FilterRace(playing: true)
        rig.survey.set(AudioSilence(bundleIDs: [excluded.bundleID], whilePlaying: [guarded]))
        try await rig.start()
        rig.source.resume.send()
        let original = try #require(await rig.source.callback)
        rig.at(3)
        rig.watch.set([process(playing: false)])
        rig.at(3.08)
        if restart {
            await rig.input.stop()
            try await rig.start()
        } else {
            await rig.input.refreshFilter()
        }
        #expect(await rig.source.current == .leavingOut([excluded.processID]))
        rig.at(3.125)
        if restart {
            original(
                AudioSamples(
                    samples: [privateLevel],
                    startedAt: rig.clock.now,
                    heardAt: rig.clock.instant
                )
            )
        }
        await rig.source.emit([call.processID: allowedLevel, excluded.processID: privateLevel])
        rig.at(3.5)
        #expect(rig.output.samples.isEmpty)
        if latePlayback { rig.watch.set([process(playing: true)]) }
        rig.at(4)
        await rig.input.refreshFilter()
        let packet = Array(repeating: allowedLevel, count: AudioChunk.transcriptionSampleRate / 10)
        let expected = latePlayback ? [] : packet
        #expect(rig.output.samples == expected)
        if latePlayback {
            rig.at(4.5)
            rig.watch.set([process(playing: false)])
            rig.at(5)
            await rig.input.refreshFilter()
        }
        rig.at(5.125)
        await rig.source.emit([call.processID: allowedLevel, excluded.processID: privateLevel])
        rig.at(5.25)
        await rig.input.refreshFilter()
        await rig.input.stop()
        #expect(rig.output.samples == expected + packet)
    }

    @Test func exclusionAddedWhileStillMutedDropsAudioFromBeforePlayback() async throws {
        let rig = FilterRace()
        try await rig.start()
        rig.source.resume.send()
        rig.at(0.1)
        await rig.source.emit([excluded.processID: privateLevel])
        rig.at(0.8)
        rig.watch.fire(.output(objectID: 42))
        rig.at(1)
        rig.watch.set([process(playing: true)])
        await rig.source.entered.wait()
        #expect(rig.input.heldSeconds == 0.1)
        rig.survey.set(AudioSilence(bundleIDs: [excluded.bundleID], whilePlaying: [guarded]))
        rig.at(2)
        await rig.input.refreshFilter()
        #expect(await rig.source.current == .hearingNothing)
        #expect(rig.input.heldSeconds == 0)
        #expect(rig.output.samples.isEmpty)
        #expect(rig.input.ledger.snapshot.released == 0)
        rig.at(3)
        rig.watch.set([process(playing: false)])
        rig.at(4)
        await rig.input.refreshFilter()
        #expect(await rig.source.current == .leavingOut([excluded.processID]))
        await rig.checkRecovery()
    }

    @Test func unchangedExclusionsKeepAllowedAudioFromBeforePlayback() async throws {
        let rig = FilterRace()
        try await rig.start()
        rig.source.resume.send()
        rig.at(0.1)
        await rig.source.emit([call.processID: allowedLevel])
        rig.at(0.8)
        rig.watch.fire(.output(objectID: 42))
        rig.at(1)
        rig.watch.set([process(playing: true)])
        await rig.source.entered.wait()
        rig.at(2)
        await rig.input.refreshFilter()
        #expect(await rig.source.current == .hearingNothing)
        let samples = rig.output.samples
        #expect(samples.count == AudioChunk.transcriptionSampleRate / 10)
        #expect(samples.allSatisfy { $0 == allowedLevel })
        await rig.input.stop()
    }

    @Test func playbackDuringStartMutesBeforeTheNextSurvey() async throws {
        let rig = FilterRace()
        rig.source.resume.send()
        await rig.source.onStart {
            rig.at(1)
            rig.watch.set([process(playing: true)])
        }
        try await rig.start()
        await rig.source.entered.wait()
        await rig.source.emit([guarded.processID: privateLevel])
        #expect(rig.input.heldSeconds == 0)
        #expect(rig.input.ledger.snapshot.drops == [.guardPlaying: 0.1])
        rig.at(2)
        await rig.input.refreshFilter()
        #expect(await rig.source.current == .hearingNothing)
        #expect(await rig.source.updates == 1)
        rig.at(3)
        rig.watch.set([process(playing: false)])
        rig.survey.set(AudioSilence(bundleIDs: [excluded.bundleID], whilePlaying: [guarded]))
        rig.at(4)
        await rig.input.refreshFilter()
        await rig.checkRecovery()
    }

    @Test func staleDelegateEventsCannotReplaceTheConverterOrStopTheActiveStream() async throws {
        let stale = NSObject()
        let active = NSObject()
        let received = DeliveredSamples()
        let stopped = Signal()
        var callbacks = AudioStreamCallbacks(
            stream: active,
            onSamples: { received.append($0) },
            onStop: { _ in stopped.send() }
        )
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let other = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let first = callbacks.output(for: active, format: format)
        let (initial, _) = try #require(first)
        let late = callbacks.output(for: stale, format: other)
        #expect(late == nil)
        let staleStop = callbacks.stopped(stale)
        #expect(staleStop == nil)
        let next = callbacks.output(for: active, format: format)
        let (current, deliver) = try #require(next)
        #expect(current === initial)
        let clock = TestClock(Date(timeIntervalSinceReferenceDate: 800_000_000))
        deliver(AudioSamples(samples: [allowedLevel], startedAt: clock.now, heardAt: clock.instant))
        #expect(received.samples == [allowedLevel])
        let activeStop = callbacks.stopped(active)
        let stop = try #require(activeStop)
        stop("current")
        await stopped.wait()
        let afterStop = callbacks.output(for: active, format: format)
        #expect(afterStop == nil)
        let duplicate = callbacks.stopped(active)
        #expect(duplicate == nil)
    }

    @Test(arguments: [true, false])
    func lateAppListCannotInvalidateReplacementStartup(beforeRegistration: Bool) async throws {
        let rig = FilterRace()
        try await rig.start()
        let entered = Signal()
        let resume = Signal()
        await rig.source.pauseNextList(
            entered: entered,
            resume: resume,
            beforeRegistration: beforeRegistration
        )
        defer { resume.send() }
        let old = Task { await rig.input.refreshFilter() }
        await entered.wait()
        await rig.input.stop()
        rig.survey.set(AudioSilence(bundleIDs: [excluded.bundleID]))
        let registered = Signal()
        let publish = Signal()
        await rig.source.pauseNextList(
            entered: registered,
            resume: publish,
            beforeRegistration: false
        )
        defer { publish.send() }
        let replacement = Task { try await rig.start() }
        try await waitUntil("a caller to wait for the privacy check") {
            rig.input.lock.withLock { rig.input.surveyWaiter != nil }
        }
        #expect(await rig.source.current == nil)
        rig.survey.onNextAnswer { Issue.record("A stale list reached the new privacy check") }
        resume.send()
        await old.value
        await registered.wait()
        rig.survey.onNextAnswer {}
        publish.send()
        try await replacement.value
        #expect(await rig.source.current == .leavingOut([excluded.processID]))
        #expect(await rig.source.updates == 0)
        await rig.checkRecovery()
    }

    @Test func aStoppedStreamCannotReportAnErrorToTheReplacement() async throws {
        let rig = FilterRace()
        try await rig.start { _ in Issue.record("A stopped stream reported an error") }
        let oldStop = try #require(await rig.source.stopCallback)
        await rig.input.stop()
        rig.survey.set(AudioSilence(bundleIDs: [excluded.bundleID]))
        let currentStop = Signal()
        try await rig.start { _ in currentStop.send() }
        oldStop("stale")
        #expect(await rig.source.current == .leavingOut([excluded.processID]))
        let liveStop = try #require(await rig.source.stopCallback)
        liveStop("current")
        await currentStop.wait()
        await rig.input.stop()
    }

    @Test(arguments: [true, false], [true, false])
    func lateSilenceCannotMuteTheNextAllowedCall(overlap: Bool, fails: Bool) async throws {
        let rig = FilterRace(failAt: fails ? 1 : nil)
        try await rig.start()
        if overlap {
            rig.at(0.1)
            await rig.source.emit([excluded.processID: privateLevel])
            rig.at(0.8)
            rig.watch.fire(.output(objectID: 42))
        }
        rig.at(1)
        rig.watch.set([process(playing: true)])
        await rig.source.entered.wait()
        await rig.source.emit([guarded.processID: privateLevel])
        if !overlap {
            rig.source.resume.send()
            await rig.input.refreshFilter()
        }
        rig.at(2)
        rig.watch.set([process(playing: false)])
        rig.survey.set(
            AudioSilence(
                bundleIDs: [excluded.bundleID],
                details: ["clean survey"],
                whilePlaying: [guarded]
            )
        )
        rig.at(3)
        defer { rig.source.resume.send() }
        let refresh = Task { await rig.input.refreshFilter() }
        await rig.cleanSurvey.wait()
        rig.source.resume.send()
        await refresh.value
        #expect(await rig.source.current == .leavingOut([excluded.processID]))
        #expect(await rig.source.maximumConcurrent == 1)
        await rig.checkRecovery()
    }

    @Test(arguments: [true, false], [true, false])
    func lateSurveyCannotReopenAGuardedStream(loosening: Bool, overlap: Bool) async throws {
        let rig = FilterRace(playing: loosening)
        try await rig.start()
        rig.at(1)
        if loosening { rig.watch.set([process(playing: false)]) }
        rig.survey.set(AudioSilence(bundleIDs: [excluded.bundleID], whilePlaying: [guarded]))
        rig.at(2)
        defer { rig.source.resume.send() }
        let refresh = Task { await rig.input.refreshFilter() }
        await rig.source.entered.wait()
        if !overlap {
            rig.source.resume.send()
            await refresh.value
            #expect(await rig.source.current == .leavingOut([excluded.processID]))
        }
        rig.at(3)
        rig.watch.set([process(playing: true)])
        await rig.source.emit([guarded.processID: privateLevel])
        rig.source.resume.send()
        await refresh.value
        if !overlap { await rig.input.refreshFilter() }
        #expect(await rig.source.current == .hearingNothing)
        #expect(await rig.source.maximumConcurrent == 1)
        rig.at(6)
        await rig.source.emit([guarded.processID: privateLevel])
        rig.at(7)
        await rig.input.refreshFilter()
        #expect(rig.output.samples.isEmpty)
        #expect(await rig.source.current == .hearingNothing)
        rig.at(8)
        rig.watch.set([process(playing: false)])
        await rig.checkRecovery()
    }

    @Test(arguments: [true, false])
    func failedSurveyUpdateBlocksSamplesUntilTheNextSuccessfulSurvey(loosening: Bool) async throws {
        let rig = FilterRace(playing: loosening, failAt: 1)
        try await rig.start()
        rig.at(1)
        if loosening { rig.watch.set([process(playing: false)]) }
        rig.survey.set(AudioSilence(bundleIDs: [excluded.bundleID], whilePlaying: [guarded]))
        rig.at(2)
        rig.source.resume.send()
        await rig.input.refreshFilter()
        #expect(await rig.source.updates == 1)
        #expect(rig.input.statusNote()?.contains("silenced") == true)
        rig.at(5)
        let callback = try #require(await rig.source.callback)
        callback(
            AudioSamples(
                samples: [privateLevel],
                startedAt: rig.clock.now,
                heardAt: rig.clock.instant
            )
        )
        #expect(rig.input.heldSeconds == 0)
        let duration = 1.0 / Double(AudioChunk.transcriptionSampleRate)
        #expect(rig.input.ledger.snapshot.drops == [.settling: duration])
        rig.at(6)
        await rig.input.refreshFilter()
        #expect(await rig.source.updates == 2)
        #expect(await rig.source.current == .leavingOut([excluded.processID]))
        #expect(rig.output.samples.isEmpty)
        await rig.checkRecovery()
    }

    @Test func failedSilenceAfterAStaleReleaseKeepsTheLocalGateClosed() async throws {
        let rig = FilterRace(playing: true, failAt: 2)
        try await rig.start()
        rig.at(1)
        rig.watch.set([process(playing: false)])
        rig.survey.set(AudioSilence(bundleIDs: [excluded.bundleID], whilePlaying: [guarded]))
        rig.at(2)
        defer { rig.source.resume.send() }
        let refresh = Task { await rig.input.refreshFilter() }
        await rig.source.entered.wait()
        rig.at(3)
        rig.watch.set([process(playing: true)])
        rig.source.resume.send()
        await refresh.value
        #expect(await rig.source.updates == 2)
        #expect(await rig.source.current == .leavingOut([excluded.processID]))
        rig.at(4)
        await rig.source.emit([guarded.processID: privateLevel])
        #expect(rig.input.heldSeconds == 0)
        #expect(rig.input.ledger.snapshot.drops == [.guardPlaying: 0.1])
        rig.at(5)
        await rig.input.refreshFilter()
        #expect(await rig.source.current == .hearingNothing)
        #expect(await rig.source.updates == 3)
        #expect(rig.output.samples.isEmpty)
        rig.at(6)
        rig.watch.set([process(playing: false)])
        await rig.checkRecovery()
    }

    @Test(arguments: [true, false])
    func stoppedSurveyCannotChangeTheNextStream(restart: Bool) async throws {
        let rig = FilterRace(playing: true)
        try await rig.start()
        let old = try #require(await rig.source.callback)
        rig.at(1)
        rig.watch.set([process(playing: false)])
        rig.at(2)
        defer { rig.source.resume.send() }
        let refresh = Task { await rig.input.refreshFilter() }
        await rig.source.entered.wait()
        await rig.input.stop()
        rig.at(3)
        if restart {
            rig.survey.set(AudioSilence(bundleIDs: [excluded.bundleID]))
            try await rig.start()
        }
        rig.source.resume.send()
        await refresh.value
        rig.at(4)
        old(
            AudioSamples(
                samples: [privateLevel],
                startedAt: rig.clock.now,
                heardAt: rig.clock.instant
            )
        )
        if restart {
            #expect(await rig.source.current == .leavingOut([excluded.processID]))
            await rig.checkRecovery()
        } else {
            #expect(await rig.source.current == nil)
            #expect(rig.output.samples.isEmpty)
        }
    }
}
