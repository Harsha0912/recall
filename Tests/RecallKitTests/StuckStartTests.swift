import Foundation
import RecallCore
import RecallProcessTestSupport
import RecallScreen
import RecallStorage
import RecallTestSupport
import Testing
import os

@testable import RecallKit

private func finishes(
    within seconds: TimeInterval,
    _ work: @escaping @Sendable () async -> Void
) async -> Bool {
    await StopDeadline.finishes(Task { await work() }, within: seconds) {
        try await Task.sleep(for: .seconds($0))
    }
}

@Suite(.serialized, .timeLimit(.minutes(4))) struct StuckStartTests {
    private func quick(_ sources: [any StatusSource]) -> LiveSources {
        LiveSources(
            sources: sources,
            stopWait: { _ in try await Task.sleep(for: .milliseconds(500)) },
            startRetryWait: { _ in try await Task.sleep(for: .milliseconds(50)) },
            answerWait: { _ in try await Task.sleep(for: .milliseconds(500)) }
        )
    }

    private func generatedText(
        _ control: RecordingControl
    ) throws -> (ScreenTextSource, MomentStore) {
        let (pipeline, store) = try makePipeline(
            (0..<4_000).map {
                makeSnapshot(
                    "generated page \($0) \(UUID().uuidString)",
                    title: "Page \($0)",
                    at: 1_800_000_000 + Double($0) * 60
                )
            }
        )
        let pause = SavedPause(control: control)
        let source = ScreenTextSource(
            pipeline: pipeline,
            interval: 0.1,
            isTrusted: { true },
            isPaused: { pause.isPaused }
        )
        return (source, store)
    }

    @Test func aPauseStopsScreenTextWhileAnotherSourceIsStuckStarting() async throws {
        let control = RecordingControl(dataDirectory: temporaryFolder())
        let (text, store) = try generatedText(control)
        let stuck = LifecycleSource(name: "Stuck")
        await stuck.holdNextStart()
        try control.write(RecordingState())
        let live = LiveSources(sources: [text, stuck])
        let starting = Task { await live.start(control: control) }
        await stuck.waitUntilStartIsEntered()
        try await waitUntil { try store.count() >= 2 }
        #expect(try store.count() >= 2)

        try control.update { $0.paused = true }
        let soonAfter = try store.count()
        try await Task.sleep(for: .seconds(3))
        #expect(try store.count() <= soonAfter + 1)
        let settled = try store.count()

        await stuck.releaseStart()
        await starting.value
        try await waitUntil { await text.statusLine() == "paused" }
        #expect(await text.statusLine() == "paused")
        #expect(try store.count() == settled)
        await live.stop()
    }

    @Test func aPauseReachesASourceThatStartsAfterTheStuckOne() async throws {
        let stuck = LifecycleSource(name: "Stuck")
        await stuck.holdNextStart()
        let later = LifecycleSource(name: "Later")
        let control = RecordingControl(dataDirectory: temporaryFolder())
        try control.write(RecordingState())
        let live = LiveSources(sources: [stuck, later])
        let starting = Task { await live.start(control: control) }
        await stuck.waitUntilStartIsEntered()
        try control.update { $0.paused = true }
        try await Task.sleep(for: .seconds(1))
        await stuck.releaseStart()
        await starting.value
        try await waitUntil { await later.lastApplied?.paused == true }
        let events = await later.events
        #expect(!events.contains("recording"))
        await live.stop()
    }

    @Test func aDeleteDoesNotWaitForAStuckStart() async throws {
        let stuck = LifecycleSource(name: "Stuck")
        await stuck.holdNextStart()
        let control = RecordingControl(dataDirectory: temporaryFolder())
        try control.write(RecordingState())
        let live = LiveSources(sources: [stuck])
        let starting = Task { await live.start(control: control) }
        await stuck.waitUntilStartIsEntered()
        let done = await finishes(within: 60) { await live.discardBuffered() }
        #expect(done)
        await stuck.releaseStart()
        await starting.value
        await live.stop()
    }

    @Test func quittingDoesNotWaitForeverForAStuckStart() async throws {
        let stuck = LifecycleSource(name: "Stuck")
        await stuck.holdNextStart()
        let control = RecordingControl(dataDirectory: temporaryFolder())
        try control.write(RecordingState())
        let live = LiveSources(sources: [stuck])
        let starting = Task { await live.start(control: control) }
        await stuck.waitUntilStartIsEntered()
        let done = await finishes(within: 60) { await live.stop() }
        #expect(done)
        await stuck.releaseStart()
        await starting.value
        await live.stop()
    }

    @Test func aStartThatFinishesAfterThePauseStaysPaused() async throws {
        let stuck = LifecycleSource(name: "Stuck")
        await stuck.holdNextStart()
        let control = RecordingControl(dataDirectory: temporaryFolder())
        try control.write(RecordingState())
        let live = quick([stuck])
        await live.start(control: control)
        #expect(await live.statusLines() == ["Stuck: not answering after 10 s"])

        try control.update { $0.paused = true }
        await live.follow(control)
        await stuck.releaseStart()
        try await waitUntil { await live.statusLines() == ["Stuck: fine"] }

        #expect(await live.statusLines() == ["Stuck: fine"])
        #expect(await stuck.lastApplied?.paused == true)
        await live.stop()
        #expect(await stuck.count("stop") == 1)
    }

    @Test func aStartThatFinishesAfterTheStopIsStoppedAgain() async throws {
        let stuck = LifecycleSource(name: "Stuck")
        await stuck.holdNextStart()
        let control = RecordingControl(dataDirectory: temporaryFolder())
        try control.write(RecordingState())
        let live = quick([stuck])
        await live.start(control: control)
        await live.stop()
        await stuck.releaseStart()
        await live.lateStopsFinished()

        #expect(await stuck.events.last == "stop")
        #expect(await stuck.count("start") == 1)
    }

    @Test func aSourceStillStartingIsNotStartedTwiceByAWake() async throws {
        let stuck = LifecycleSource(name: "Stuck")
        await stuck.holdNextStart()
        let control = RecordingControl(dataDirectory: temporaryFolder())
        try control.write(RecordingState())
        let live = quick([stuck])
        await live.start(control: control)
        await live.stop()
        await live.start(control: control)
        #expect(await stuck.count("start") == 1)
        await stuck.releaseStart()
        await live.lateStopsFinished()
        #expect(await stuck.count("start") == 2)
        let events = await stuck.events
        #expect(events.lastIndex(of: "start") ?? 0 > events.lastIndex(of: "stop") ?? 0)
        await live.stop()
    }

    @Test func aSlowStartJoinsByItselfAndSaysSoUntilThen() async throws {
        let rig = try await LifecycleRig()
        let slow = LifecycleSource(name: "Screen text")
        await slow.holdNextStart()
        let live = quick([AwayAwareSource(wrapping: slow, gate: rig.gate)])
        await MainActor.run { rig.coordinator.sources = live }
        await rig.started()
        #expect(await rig.coordinator.status.subsystems.capture == "not recording")

        try rig.control.update { $0.paused = true }
        try await waitUntil {
            await rig.coordinator.status.stillStopping == ["Screen text"]
        }
        #expect(await rig.coordinator.status.stillStopping == ["Screen text"])
        #expect(await rig.coordinator.status.subsystems.capture == "pausing")
        #expect(await rig.coordinator.isPausing)

        try rig.control.update { $0.paused = false }
        await slow.releaseStart()
        try await waitUntil {
            await rig.coordinator.status.subsystems.capture == "recording"
        }
        #expect(await rig.coordinator.status.subsystems.capture == "recording")
        #expect(await rig.coordinator.status.stillStopping == nil)
        #expect(await slow.lastApplied?.paused == false)
        #expect(await slow.count("start") == 1)
        await rig.finish()
    }

    @Test func thePauseIsOnlyShownAsDoneOnceEveryRecorderHasClosed() async throws {
        let rig = try await LifecycleRig()
        let slow = SlowToApply()
        let live = LiveSources(sources: [slow])
        await MainActor.run { rig.coordinator.sources = live }
        await rig.started()
        #expect(await rig.coordinator.status.subsystems.capture == "recording")
        await slow.hold()

        try rig.control.update { $0.paused = true }
        await MainActor.run {
            rig.coordinator.controlChanged()
            #expect(rig.coordinator.isPausing)
            #expect(rig.coordinator.status.subsystems.capture == "pausing")
            #expect(rig.coordinator.status.subsystems.audio == "pausing")
        }
        try await waitUntil { await slow.isHolding }
        try await Task.sleep(for: .seconds(1))
        #expect(await rig.coordinator.isPausing)

        await slow.release()
        try await waitUntil { await !rig.coordinator.isPausing }
        #expect(await rig.coordinator.status.subsystems.capture == "paused")

        try rig.control.update { $0.paused = false }
        await MainActor.run { rig.coordinator.controlChanged() }
        #expect(await !rig.coordinator.isPausing)
        await rig.finish()
    }

    @Test func aSlowStartThatFailsInTheEndIsTriedAgain() async throws {
        let slow = FailsOnceLate()
        let control = RecordingControl(dataDirectory: temporaryFolder())
        try control.write(RecordingState())
        let live = quick([slow])
        await live.start(control: control)
        await slow.release()
        try await waitUntil { await slow.starts == 2 }
        #expect(await slow.starts == 2)
        try await waitUntil { await live.statusLines() == ["Slow: fine"] }
        #expect(await live.statusLines() == ["Slow: fine"])
        await live.stop()
    }

    @Test func aDeleteSaysWhetherEveryRecorderConfirmed() async throws {
        let stuck = LifecycleSource(name: "Stuck")
        await stuck.holdNextStart()
        let control = RecordingControl(dataDirectory: temporaryFolder())
        try control.write(RecordingState())
        let live = LiveSources(
            sources: [stuck],
            stopWait: { _ in try await Task.sleep(for: .milliseconds(500)) },
            answerWait: { _ in try await Task.sleep(for: .seconds(2)) }
        )
        await live.start(control: control)
        #expect(await live.discardBuffered())
        await stuck.releaseStart()
        await live.stop()
        await live.lateStopsFinished()

        let silent = NeverDiscards()
        let other = quick([silent])
        await other.start(control: control)
        #expect(await !other.discardBuffered())
        await silent.release()
        await other.stop()
    }

    @Test(arguments: HangingCalls.Call.allCases)
    func noCallThatNeverEndsCanHoldBackAPauseOrTheStop(call: HangingCalls.Call) async throws {
        let hanging = HangingCalls(call)
        let later = LifecycleSource(name: "Later")
        let control = RecordingControl(dataDirectory: temporaryFolder())
        try control.write(RecordingState())
        let live = quick([hanging, later])
        await live.start(control: control)
        let asking = Task {
            switch call {
            case .speech: _ = await live.saveSpeechAtNextPause(heardBy: Date())
            case .save: await live.saveBuffered(capturedIn: [Date.distantPast...Date()])
            case .discard: await live.discardBuffered()
            case .status: _ = await live.report()
            }
        }
        try control.update { $0.paused = true }
        try await waitUntil { await later.lastApplied?.paused == true }
        #expect(await later.lastApplied?.paused == true)
        #expect(await finishes(within: 60) { await asking.value })
        #expect(await finishes(within: 60) { _ = await live.report() })
        #expect(await finishes(within: 60) { await live.stop() })
        await hanging.release()
        await live.lateStopsFinished()
    }

    @Test func aPauseAndResumeBetweenTwoLooksDoesNotLeaveALaterSourcePaused() async throws {
        let stuck = SlowToApply()
        let later = LifecycleSource(name: "Later")
        let control = RecordingControl(dataDirectory: temporaryFolder())
        try control.write(RecordingState())
        let live = LiveSources(sources: [stuck, later])
        await live.start(control: control)
        await stuck.hold()
        let following = Task { await live.follow(control) }
        try await waitUntil { await stuck.isHolding }
        try control.update { $0.paused = true }
        await stuck.release()
        await following.value
        try control.update { $0.paused = false }
        try await waitUntil { await later.lastApplied?.paused == false }
        try await Task.sleep(for: .seconds(1))
        #expect(await later.lastApplied?.paused == false)
        await live.stop()
    }

    @Test func aStuckChangeIsNotForgottenAcrossASleep() async throws {
        let stuck = SlowToApply()
        let control = RecordingControl(dataDirectory: temporaryFolder())
        try control.write(RecordingState())
        let live = quick([stuck])
        await live.start(control: control)
        await stuck.hold()
        await live.follow(control)
        await live.stop()
        await live.start(control: control)
        #expect(await live.statusLines() == ["Slow: stop still running after 10 s"])
        #expect(await stuck.starts == 1)
        await stuck.release()
        await live.lateStopsFinished()
        #expect(await stuck.starts == 2)
        #expect(await live.statusLines() == ["Slow: fine"])
        await live.stop()
    }

    @Test func quitEndsAndKeepsWhatWasSaved() async throws {
        let rig = try await LifecycleRig()
        try rig.control.write(RecordingState())
        let (text, store) = try generatedText(rig.control)
        let stuck = LifecycleSource(name: "Stuck")
        await stuck.holdNextStart()
        let live = LiveSources(sources: [text, stuck])
        await MainActor.run { rig.coordinator.sources = live }
        await MainActor.run { rig.coordinator.startSources() }
        await stuck.waitUntilStartIsEntered()
        try await waitUntil { try store.count() >= 3 }
        let coordinator = rig.coordinator
        await MainActor.run { coordinator.stopSources() }
        let before = try store.count()
        #expect(await finishes(within: 60) { await coordinator.idle() })
        let after = try store.count()
        #expect(after >= before)
        try await Task.sleep(for: .seconds(1))
        #expect(try store.count() == after)
        await stuck.releaseStart()
        await live.lateStopsFinished()
        await rig.finish()
    }

    @Test(arguments: [true, false])
    func aPauseThatEndsWithinTheSameReadSavesNothing(canBeSaved: Bool) async throws {
        let control = RecordingControl(dataDirectory: temporaryFolder())
        try control.write(RecordingState())
        let observation = control.observe(every: 600) { _ in }
        defer { observation.cancel() }
        let folder = control.dataDirectory.path
        if !canBeSaved {
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        }
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
        }
        let file = control.fileStamp()
        let pause = SavedPause(control: control)
        let store = try RecallDatabase.open(
            in: temporaryFolder(),
            keyStore: InMemoryKeyStore()
        ).moments
        let source = ScreenTextSource(
            pipeline: CapturePipeline(
                provider: PausingProvider(control: control, resumes: true),
                store: store,
                exclusions: .defaults
            ),
            interval: 60,
            isTrusted: { true },
            isPaused: { pause.isPaused },
            changes: pause.changes
        )
        await source.tick()
        #expect((control.fileStamp() == file) == !canBeSaved)
        #expect(!pause.isPaused)
        #expect(try store.count() == 0)
        await source.tick()
        #expect(try store.count() == 1)
    }

    @Test func aStartThatFailsLateDuringAPauseStillConfirmsThePause() async throws {
        let slow = FailsOnceLate()
        let control = RecordingControl(dataDirectory: temporaryFolder())
        try control.write(RecordingState())
        let live = quick([slow])
        await live.start(control: control)
        try control.update { $0.paused = true }
        await live.follow(control)
        #expect(await !live.report().pauseConfirmed)
        await slow.release()
        try await waitUntil { await live.report().pauseConfirmed }
        #expect(await live.report().pauseConfirmed)
        try control.update { $0.paused = false }
        await live.follow(control)
        try await waitUntil { await slow.starts == 2 }
        #expect(await slow.starts == 2)
        await live.stop()
    }

    @Test func aRetryThatComesDueWhileItsRecorderIsStuckIsNotLost() async throws {
        let source = FailsThenHangs()
        let control = RecordingControl(dataDirectory: temporaryFolder())
        try control.write(RecordingState())
        let retry = TestGate()
        let live = LiveSources(
            sources: [source],
            stopWait: { _ in try await Task.sleep(for: .milliseconds(500)) },
            startRetryWait: { _ in await retry.wait() },
            answerWait: { _ in try await Task.sleep(for: .milliseconds(500)) }
        )
        await live.start(control: control)
        #expect(await source.starts == 1)
        #expect(await !live.discardBuffered())
        #expect(await live.statusLines() == ["Slow: not answering after 10 s"])
        await retry.open()
        try await Task.sleep(for: .seconds(1))
        #expect(await source.starts == 1)
        await source.release()
        try await waitUntil { await source.starts == 2 }
        #expect(await source.starts == 2)
        await live.stop()
    }

    @Test func aPauseThatLandsDuringAReadSavesNothing() async throws {
        let control = RecordingControl(dataDirectory: temporaryFolder())
        try control.write(RecordingState())
        let pause = SavedPause(control: control)
        let store = try RecallDatabase.open(
            in: temporaryFolder(),
            keyStore: InMemoryKeyStore()
        ).moments
        let source = ScreenTextSource(
            pipeline: CapturePipeline(
                provider: PausingProvider(control: control),
                store: store,
                exclusions: .defaults
            ),
            interval: 60,
            isTrusted: { true },
            isPaused: { pause.isPaused }
        )
        await source.tick()
        #expect(try store.count() == 0)
        try control.update { $0.paused = false }
        try control.update { $0.callMode = false }
        #expect(!pause.isPaused)
    }

    @Test(arguments: [false, true])
    func textBeingSavedDuringADeleteOrAPauseIsNotCommitted(deletes: Bool) async throws {
        let (pipeline, store) = try makePipeline([
            makeSnapshot("generated page one", title: "One", at: 1_800_000_000),
            makeSnapshot("generated page two", title: "Two", at: 1_800_000_600),
        ])
        let paused = OSAllocatedUnfairLock(initialState: false)
        let discards = OSAllocatedUnfairLock(initialState: 0)
        let asks = OSAllocatedUnfairLock(initialState: 0)
        pipeline.maySave = {
            let ask = asks.withLock { asks in
                asks += 1
                return asks
            }
            if ask == 5 {
                if deletes {
                    discards.withLock { $0 += 1 }
                } else {
                    paused.withLock { $0 = true }
                }
            }
            return !paused.withLock { $0 }
        }
        pipeline.discards = { discards.withLock { $0 } }
        #expect(try pipeline.captureOnce() == .nothingOnScreen)
        #expect(asks.withLock { $0 } == 6)
        #expect(try store.count() == 0)

        paused.withLock { $0 = false }
        guard case .saved = try pipeline.captureOnce() else {
            Issue.record("the next page was not saved")
            return
        }
        #expect(try store.count() == 1)
    }

    @Test func aDeleteReachesTextThatIsBeingSaved() async throws {
        let control = RecordingControl(dataDirectory: temporaryFolder())
        try control.write(RecordingState())
        let gate = DispatchSemaphore(value: 0)
        let asks = OSAllocatedUnfairLock(initialState: 0)
        let (pipeline, store) = try makePipeline([makeSnapshot("generated page")])
        let source = ScreenTextSource(
            pipeline: pipeline,
            interval: 60,
            isTrusted: { true },
            isPaused: {
                let ask = asks.withLock { asks in
                    asks += 1
                    return asks
                }
                if ask == 6 { _ = gate.wait(timeout: .now() + .seconds(longestWait)) }
                return false
            }
        )
        let reading = Task.detached { await source.tick() }
        try await waitUntil { asks.withLock { $0 } == 6 }
        #expect(asks.withLock { $0 } == 6)
        let discarding = Task { await source.discardBuffered() }
        try await Task.sleep(for: .milliseconds(500))
        gate.signal()
        _ = await reading.value
        await discarding.value
        #expect(try store.count() == 0)
    }

    @Test func theSavedPauseIsSeenAtOnceAndAnUnreadableFileCountsAsPaused() throws {
        let control = RecordingControl(dataDirectory: temporaryFolder())
        try control.write(RecordingState())
        let pause = SavedPause(control: control)
        #expect(!pause.isPaused)
        for paused in [true, false, true, false] {
            try control.update { $0.paused = paused }
            #expect(pause.isPaused == paused)
        }
        try Data("{\"paused\": fal".utf8).write(to: control.fileURL)
        #expect(pause.isPaused)
        try control.write(RecordingState())
        #expect(!pause.isPaused)
    }

    @Test func recordingGoesOnWhenTheControlFileDisappearsAndComesBack() async throws {
        let control = RecordingControl(dataDirectory: temporaryFolder())
        try control.write(RecordingState())
        let (text, store) = try generatedText(control)
        let pause = SavedPause(control: control)
        let live = LiveSources(sources: [text])
        await live.start(control: control)
        try await waitUntil { try store.count() >= 2 }

        try FileManager.default.removeItem(at: control.fileURL)
        #expect(!pause.isPaused)
        let whenGone = try store.count()
        try await waitUntil { try store.count() >= whenGone + 5 }
        #expect(try store.count() >= whenGone + 5)

        try control.write(RecordingState())
        #expect(!pause.isPaused)
        let whenBack = try store.count()
        try await waitUntil { try store.count() >= whenBack + 5 }
        #expect(try store.count() >= whenBack + 5)

        try control.update { $0.paused = true }
        #expect(pause.isPaused)
        await live.stop()
    }

    @Test func aSourceThatStopsAnsweringDoesNotHoldBackTheOthers() async throws {
        let stuck = SlowToApply()
        let later = LifecycleSource(name: "Later")
        let control = RecordingControl(dataDirectory: temporaryFolder())
        try control.write(RecordingState())
        let live = LiveSources(
            sources: [stuck, later],
            answerWait: { _ in try await Task.sleep(for: .seconds(1)) }
        )
        await live.start(control: control)
        await stuck.hold()
        try control.update { $0.paused = true }
        try await waitUntil { await later.lastApplied?.paused == true }
        #expect(await later.lastApplied?.paused == true)
        try control.update { $0.paused = false }
        try await waitUntil { await later.lastApplied?.paused == false }
        #expect(await later.lastApplied?.paused == false)
        await stuck.release()
        try await waitUntil { await stuck.last?.paused == false }
        #expect(await stuck.last?.paused == false)
        await live.stop()
    }
}

private final class PausingProvider: ScreenSnapshotProvider {
    private let control: RecordingControl
    private var resumes: Bool

    init(control: RecordingControl, resumes: Bool = false) {
        self.control = control
        self.resumes = resumes
    }

    private var reads = 0

    func snapshot() throws -> ScreenSnapshot? {
        reads += 1
        if !resumes || reads == 1 {
            do {
                try control.update { $0.paused = true }
            } catch let error as RecordingControlError where error.isPausedAnyway {}
        }
        if resumes, reads == 1 { try control.update { $0.paused = false } }
        return makeSnapshot("generated page read while the pause was saved")
    }

    func forgetLastRead() {}
}

private actor SlowToApply: CaptureSource {
    nonisolated let name = "Slow"
    private(set) var last: RecordingState?
    private var holds = false
    private var held: [CheckedContinuation<Void, Never>] = []

    private(set) var starts = 0
    var isHolding: Bool { !held.isEmpty }

    func start() async throws { starts += 1 }
    func stop() async {}
    func statusLine() async -> String { "fine" }

    func apply(_ state: RecordingState) async {
        last = state
        if holds { await withCheckedContinuation { held.append($0) } }
    }

    func hold() { holds = true }

    func release() {
        holds = false
        held.forEach { $0.resume() }
        held = []
    }
}

private actor FailsOnceLate: CaptureSource {
    nonisolated let name = "Slow"
    private(set) var starts = 0
    private var held: CheckedContinuation<Void, Never>?

    func start() async throws {
        starts += 1
        guard starts == 1 else { return }
        await withCheckedContinuation { held = $0 }
        throw CocoaError(.featureUnsupported)
    }

    func release() {
        held?.resume()
        held = nil
    }

    func stop() async {}
    func apply(_ state: RecordingState) async {}
    func statusLine() async -> String { "fine" }
}

private actor TestGate {
    private var isOpen = false
    private var held: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { held.append($0) }
    }

    func open() {
        isOpen = true
        held.forEach { $0.resume() }
        held = []
    }
}

private actor FailsThenHangs: CaptureSource {
    nonisolated let name = "Slow"
    private(set) var starts = 0
    private var isReleased = false
    private var held: [CheckedContinuation<Void, Never>] = []

    func start() async throws {
        starts += 1
        if starts == 1 { throw CocoaError(.featureUnsupported) }
    }

    func stop() async {}
    func apply(_ state: RecordingState) async {}
    func statusLine() async -> String { "fine" }

    func discardBuffered() async {
        guard !isReleased else { return }
        await withCheckedContinuation { held.append($0) }
    }

    func release() {
        isReleased = true
        held.forEach { $0.resume() }
        held = []
    }
}

private actor NeverDiscards: CaptureSource {
    nonisolated let name = "Silent"
    private var held: [CheckedContinuation<Void, Never>] = []

    func start() async throws {}
    func stop() async {}
    func apply(_ state: RecordingState) async {}
    func statusLine() async -> String { "fine" }
    func discardBuffered() async { await withCheckedContinuation { held.append($0) } }

    func release() {
        held.forEach { $0.resume() }
        held = []
    }
}

actor HangingCalls: CaptureSource {
    enum Call: CaseIterable, Sendable { case speech, save, discard, status }

    nonisolated let name = "Audio"
    private let call: Call
    private var isReleased = false
    private var held: [CheckedContinuation<Void, Never>] = []

    init(_ call: Call) { self.call = call }

    private func hang(_ asked: Call) async {
        guard asked == call, !isReleased else { return }
        await withCheckedContinuation { held.append($0) }
    }

    func release() {
        isReleased = true
        held.forEach { $0.resume() }
        held = []
    }

    func start() async throws {}
    func stop() async {}
    func apply(_ state: RecordingState) async {}
    func discardBuffered() async { await hang(.discard) }

    func statusLine() async -> String {
        await hang(.status)
        return "fine"
    }

    func saveSpeechAtNextPause(heardBy cutoff: Date) async -> Bool {
        await hang(.speech)
        return false
    }

    func saveBuffered(capturedIn ranges: [ClosedRange<Date>]) async -> Task<Void, Never>? {
        await hang(.save)
        return nil
    }
}
