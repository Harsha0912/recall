import Foundation
import RecallCore
import RecallProcessTestSupport
import Testing
import os

@testable import RecallAudio

private actor PrivacyCheck {
    nonisolated let gate = TestTimer()
    private var stalled = false
    private var expired = 0
    private(set) var pending = 0

    func stall() { stalled = true }

    func answer() async -> AudioSilence {
        if stalled {
            pending += 1
            await gate.wait()
            stalled = false
            pending -= 1
        }
        return AudioSilence(bundleIDs: [])
    }

    func expireWhenPending() async {
        let limit = ContinuousClock.now + .seconds(longestWait)
        while !Task.isCancelled {
            guard ContinuousClock.now < limit else {
                Issue.record("The synthetic privacy check did not settle")
                return
            }
            if pending > expired {
                expired += 1
                return
            }
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    nonisolated func release() {
        gate.setFiresAtOnce(true)
        gate.releaseAll()
    }
}

private struct StallRig {
    let clock = TestClock(Date(timeIntervalSinceReferenceDate: 1_000))
    let check = PrivacyCheck()
    let source: FakeSystemAudioSource
    let watch = FakeOutputWatch()
    let delivered = OSAllocatedUnfairLock(initialState: [Float]())

    init() {
        source = FakeSystemAudioSource(apps: [], heard: { [clock] in clock.heard(at: $0) })
    }

    func makeInput(
        survey: SilencedApps? = nil,
        deadline: SurveyDeadline? = nil
    ) -> SystemAudioInput {
        SystemAudioInput(
            silencedApps: survey ?? { [check] in await check.answer() },
            source: source,
            runningApps: { [source] in source.listed },
            now: { [clock] in clock.instant },
            refreshInterval: nil,
            deadline: deadline
                ?? SurveyDeadline(sleep: { [check] _ in await check.expireWhenPending() }),
            sourceDeadline: .anHour,
            filterDeadline: .anHour,
            outputWatch: watch,
            ledger: AudioHoldLedger(now: { [clock] in clock.instant }, write: { _ in }),
            logSurvey: { _ in },
            ownApp: nil,
            previews: PreviewAudioGate()
        )
    }

    func start(meeting: ListedApp? = nil) async throws -> SystemAudioInput {
        let input = makeInput()
        if let meeting {
            source.setApps([meeting])
            input.meeting.useManual(false)
            input.meeting.renew(meeting)
        }
        try await connect(input)
        await check.stall()
        return input
    }

    func connect(_ input: SystemAudioInput) async throws {
        try await input.start(
            onSamples: { [delivered] piece in
                delivered.withLock { $0.append(contentsOf: piece.samples) }
            },
            onStop: { _ in }
        )
    }

    func finishCheck(_ input: SystemAudioInput) async throws {
        check.release()
        try await waitUntil("every privacy check to end") {
            guard await check.pending == 0 else { return false }
            return input.lock.withLock { !input.surveyCalls.anyOverdue }
        }
    }
}

private final class Remains: @unchecked Sendable {
    private let lock = NSLock()
    private weak var stored: AnyObject?

    init(_ object: AnyObject) { stored = object }

    var isGone: Bool { lock.withLock { stored == nil } }
}

@Suite(.timeLimit(.minutes(10))) struct SystemAudioPrivacyStallTests {
    @Test func stalledPrivacyCheckDoesNotMultiplyOrInterruptMicDelivery() async throws {
        let rig = StallRig()
        defer { rig.check.release() }
        let input = try await rig.start()
        let mic = FakeAudioInput(heard: { rig.clock.heard(at: $0) })
        let received = OSAllocatedUnfairLock(initialState: [Float]())
        let batcher = AudioSampleBatcher(minimumSamples: 1) { piece in
            received.withLock { $0.append(contentsOf: piece.samples) }
        }
        batcher.started(at: rig.clock.instant)
        try await mic.start(
            onSamples: { batcher.add($0, at: rig.clock.instant) },
            onStop: { _ in Issue.record("Unexpected mic stop") }
        )
        for attempt in 1...16 {
            rig.source.push([-1], startingAt: rig.clock.now)
            rig.clock.set(rig.clock.wall(at: Double(attempt)))
            await input.refreshFilter()
            mic.push([Float(attempt)], startingAt: rig.clock.now)
            #expect(input.heldSeconds == 0)
            #expect(await rig.check.pending == 1)
        }
        #expect(rig.source.listingCount == 2)
        #expect(input.statusNote() == "silenced: the privacy check did not finish")
        #expect(rig.delivered.withLock { $0 }.isEmpty)
        #expect(received.withLock { $0 } == (1...16).map { Float($0) })
        #expect(mic.startCount == 1)
        #expect(batcher.deliveryIssue(at: rig.clock.instant) == nil)
        try await rig.finishCheck(input)
        rig.source.push([0.25], startingAt: rig.clock.now)
        rig.clock.set(rig.clock.wall(at: 17))
        await input.refreshFilter()
        #expect(rig.delivered.withLock { $0 } == [0.25])
        #expect(input.statusNote() == nil)
        #expect(rig.source.startCount == 1)
        await mic.stop()
        batcher.close()
        await input.stop()
        #expect(!rig.watch.isWatching)
        #expect(!rig.source.isRunning)
    }

    @Test func latePacketsFromTheOverdueIntervalCannotPassACleanSurvey() async throws {
        let rig = StallRig()
        defer { rig.check.release() }
        let input = try await rig.start()
        await input.refreshFilter()
        rig.clock.set(rig.clock.wall(at: 1))
        rig.source.push([-1], startingAt: rig.clock.now)
        #expect(input.heldSeconds == 0)
        rig.clock.set(rig.clock.wall(at: 2))
        try await rig.finishCheck(input)
        rig.source.push([-2], startingAt: rig.clock.wall(at: 1.5))
        rig.source.push([0.25], startingAt: rig.clock.now)
        rig.clock.set(rig.clock.wall(at: 3))
        await input.refreshFilter()
        #expect(rig.delivered.withLock { $0 } == [0.25])
        await input.stop()
    }

    enum Overlap: CaseIterable, Sendable {
        case renew, revoke, cancel, overdue
    }

    @Test(arguments: Overlap.allCases)
    func replacementGetsItsOwnDeadline(_ action: Overlap) async throws {
        let rig = StallRig()
        let clock = rig.clock
        let origin = clock.instant
        let deadlines = OSAllocatedUnfairLock(initialState: [ContinuousClock.Instant]())
        let first = FakeSurvey(AudioSilence(bundleIDs: []))
        let second = FakeSurvey(AudioSilence(bundleIDs: []))
        let active = OSAllocatedUnfairLock(initialState: first)
        defer {
            first.stopHanging()
            second.stopHanging()
        }
        let input = rig.makeInput(
            survey: { await active.withLock { $0 }.answer() },
            deadline: SurveyDeadline { duration in
                let due = clock.instant + duration
                deadlines.withLock { $0.append(due) }
                let limit = ContinuousClock.now + .seconds(longestWait)
                while !Task.isCancelled, clock.instant < due {
                    guard ContinuousClock.now < limit else {
                        Issue.record("The synthetic survey deadline did not settle")
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(1))
                }
            }
        )
        let prior = ListedApp(processID: 1, bundleID: "test.prior")
        let app = ListedApp(processID: 2, bundleID: "test.approved")
        rig.source.setApps([prior])
        input.meeting.useManual(false)
        input.meeting.renew(prior)
        try await rig.connect(input)
        first.hang()
        let old = Task { await input.refreshFilter() }
        try await waitUntil("the first check and two deadlines") {
            first.isWaiting && deadlines.withLock { $0.count == 2 }
        }
        clock.set(clock.wall(at: 1))
        await input.stop()
        second.hang()
        active.withLock { $0 = second }
        rig.source.setApps([app])
        input.meeting.renew(app)
        let next = Task { try await rig.connect(input) }
        try await waitUntil("a caller to wait for the privacy check") {
            input.lock.withLock { input.surveyWaiter != nil }
        }
        for second in 2...4 {
            clock.set(clock.wall(at: Double(second)))
            #expect(input.meeting.renew(app, continuing: true))
        }
        #expect(!rig.source.isRunning)
        #expect(rig.source.listingCount == 2)
        #expect(deadlines.withLock { $0.count } == 2)
        switch action {
        case .cancel:
            next.cancel()
        case .overdue:
            clock.set(clock.wall(at: 5))
        case .revoke:
            input.meeting.end()
            first.stopHanging()
        case .renew:
            first.stopHanging()
        }
        if action != .renew {
            if action == .overdue {
                await #expect(throws: SurveyStillRunning.self) { try await next.value }
            } else {
                await #expect(throws: CancellationError.self) { try await next.value }
            }
            #expect(input.lock.withLock { input.surveyWaiter == nil })
            #expect(rig.source.listingCount == 2)
            #expect(!rig.source.isRunning)
            #expect(!rig.watch.isWatching)
            first.stopHanging()
            await old.value
            await input.stop()
            return
        }
        await old.value
        try await waitUntil("the second check and three deadlines") {
            second.isWaiting && deadlines.withLock { $0.count == 3 }
        }
        #expect(deadlines.withLock { $0.last } == origin + .seconds(9))
        for second in 5...7 {
            clock.set(clock.wall(at: Double(second)))
            #expect(input.meeting.renew(app, continuing: true))
        }
        second.stopHanging()
        try await next.value
        #expect(rig.source.listingCount == 3)
        #expect(rig.source.filters == [.only(prior), .only(app)])
        #expect(input.meeting.renew(app, continuing: true))
        await input.stop()
    }

    @Test func pauseAndRestartCannotBypassAnOutstandingCheck() async throws {
        let rig = StallRig()
        defer { rig.check.release() }
        let input = try await rig.start()
        let original = input.bufferedGeneration
        rig.source.push([-1], startingAt: rig.clock.now)
        await input.refreshFilter()
        input.meeting.setSuspended(true, discarding: true)
        await input.stop()
        await #expect(throws: CancellationError.self) { try await rig.connect(input) }
        input.meeting.setSuspended(false, discarding: false)
        for _ in 0..<3 {
            await #expect(throws: SurveyStillRunning.self) { try await rig.connect(input) }
            #expect(!rig.watch.isWatching)
            #expect(!rig.source.isRunning)
        }
        #expect(await rig.check.pending == 1)
        #expect(rig.source.listingCount == 2)
        try await rig.finishCheck(input)
        #expect(!input.allowsBufferedAudio(generation: original))
        #expect(rig.source.startCount == 1)
        try await rig.connect(input)
        #expect(rig.source.listingCount == 3)
        rig.source.push([0.5], startingAt: rig.clock.now)
        rig.clock.set(rig.clock.wall(at: 1))
        await input.refreshFilter()
        #expect(rig.delivered.withLock { $0 } == [0.5])
        await input.stop()
    }

    @Test func lateCheckCannotRestoreRevokedPermissionOrApproveAReplacement() async throws {
        let rig = StallRig()
        defer { rig.check.release() }
        let app = ListedApp(processID: 10, bundleID: "test.original")
        let replacement = ListedApp(processID: 10, bundleID: "test.replacement")
        let input = try await rig.start(meeting: app)
        let original = input.bufferedGeneration
        rig.source.push([-1], startingAt: rig.clock.now)
        try #require(input.heldSeconds > 0)
        await input.refreshFilter()
        #expect(!input.allowsBufferedAudio(generation: original))
        #expect(input.heldSeconds == 0)
        rig.source.setPermission(.missing("synthetic"))
        rig.source.setApps([replacement])
        try await rig.finishCheck(input)
        #expect(!input.meeting.renew(replacement, continuing: true))
        #expect(!input.meeting.renew(app, continuing: true))
        rig.source.push([-2], startingAt: rig.clock.now)
        await input.refreshFilter()
        await input.stop()
        input.meeting.renew(replacement)
        await #expect(throws: CancellationError.self) { try await rig.connect(input) }
        #expect(rig.source.filters == [.only(app)])
        #expect(rig.source.listingCount == 2)
        rig.source.setPermission(.granted)
        #expect(!input.meeting.renew(replacement, continuing: true))
        input.meeting.renew(replacement)
        try await rig.connect(input)
        #expect(rig.source.filters == [.only(app), .only(replacement)])
        rig.source.push([0.75], startingAt: rig.clock.now)
        rig.clock.set(rig.clock.wall(at: 1))
        await input.refreshFilter()
        #expect(rig.delivered.withLock { $0 } == [0.75])
        await input.stop()
    }

    @Test func stoppedInputsAndDriversAreReleasedWhileChecksAreWaiting() async throws {
        var checks: [PrivacyCheck] = []
        defer { checks.forEach { $0.release() } }
        for _ in 0..<4 {
            let retired: Remains
            let driver: Remains
            do {
                let rig = StallRig()
                checks.append(rig.check)
                let input = try await rig.start()
                retired = Remains(input)
                driver = Remains(rig.source)
                await input.refreshFilter()
                await input.stop()
                #expect(!rig.watch.isWatching)
                #expect(!rig.source.isRunning)
            }
            try await waitUntil("the retired check to be let go") { retired.isGone }
            try await waitUntil("the driver to be let go") { driver.isGone }
        }
        for check in checks { #expect(await check.pending == 1) }
    }
}

extension SystemAudioPrivacyStallTests {
    @Test func recorderRetriesOnlySystemWhileMicKeepsDelivering() async throws {
        let rig = StallRig()
        let input = rig.makeInput()
        let mic = FakeAudioInput(heard: { rig.clock.heard(at: $0) })
        let retries = RetrySteps()
        let context = try makeTestContext()
        defer {
            rig.check.release()
            retries.finish()
            try? FileManager.default.removeItem(at: context.dataDirectory)
        }
        let recorder = AudioRecorder(
            context: context,
            chunkHandler: CollectingHandler(),
            inputs: [.mic: mic, .system: input],
            options: AudioRecorderOptions(),
            timing: RetryTiming(wait: { await retries.wait($0) }),
            workFolder: context.dataDirectory.appendingPathComponent("work"),
            watchesSleep: false,
            reportsStreamCounts: true,
            now: { rig.clock.instant }
        )
        await rig.check.stall()
        await recorder.apply(RecordingState(callMode: true))
        try await recorder.start()
        for count in 1...2 {
            try await waitUntil("the next retry") { retries.requested.count == count }
            let line = await recorder.statusLine()
            #expect(line.contains("mic recording, system waiting to retry"))
            #expect(line.contains("the privacy check did not finish"))
            #expect(await rig.check.pending == 1)
            #expect(rig.source.listingCount == 1)
            mic.push([0.5], startingAt: rig.clock.now)
            try await waitUntil("the microphone's samples to be counted") {
                await recorder.statusDetails().contains {
                    $0.hasPrefix("mic totals: processed samples \(count),")
                }
            }
            if count == 1 { retries.advance() }
        }
        #expect(retries.requested == [5, 10])
        try await rig.finishCheck(input)
        retries.advance()
        try await waitUntil("both streams to record") {
            await recorder.statusLine().contains("mic recording, system recording")
        }
        rig.source.push([0.25], startingAt: rig.clock.now)
        rig.clock.set(rig.clock.wall(at: 1))
        await input.refreshFilter()
        try await waitUntil("the system sample to be counted") {
            await recorder.statusDetails().contains {
                $0.hasPrefix("system totals: processed samples 1,")
            }
        }
        #expect(mic.startCount == 1)
        #expect(rig.source.startCount == 1)
        await recorder.apply(RecordingState(paused: true))
        #expect(!mic.isRunning)
        #expect(!rig.source.isRunning)
        await recorder.stop()
    }
}
