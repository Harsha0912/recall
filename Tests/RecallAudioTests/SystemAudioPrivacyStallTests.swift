import Foundation
import RecallCore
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
        while !Task.isCancelled {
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

    func start(meeting: ListedApp? = nil) async throws -> SystemAudioInput {
        let input = SystemAudioInput(
            silencedApps: { [check] in await check.answer() },
            source: source,
            runningApps: { [source] in source.listed },
            now: { [clock] in clock.instant },
            refreshInterval: nil,
            deadline: SurveyDeadline(sleep: { [check] _ in await check.expireWhenPending() }),
            outputWatch: watch,
            ledger: AudioHoldLedger(now: { [clock] in clock.instant }, write: { _ in }),
            logSurvey: { _ in },
            ownApp: nil,
            previews: PreviewAudioGate()
        )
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
        try #require(
            await eventually(within: 3) {
                guard await check.pending == 0 else { return false }
                return input.lock.withLock { !input.surveyCalls.anyOverdue }
            }
        )
    }
}

@Suite(.timeLimit(.minutes(1))) struct SystemAudioPrivacyStallTests {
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

    @Test func stoppedInputIsReleasedWhilePrivacyCheckIsStillWaiting() async throws {
        let rig = StallRig()
        defer { rig.check.release() }
        weak var retired: SystemAudioInput?
        do {
            let input = try await rig.start()
            retired = input
            await input.refreshFilter()
            await input.stop()
        }
        #expect(await rig.check.pending == 1)
        #expect(!rig.watch.isWatching)
        #expect(!rig.source.isRunning)
        #expect(retired == nil)
    }
}
