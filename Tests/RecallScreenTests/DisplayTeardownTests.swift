import Foundation
import ScreenCaptureKit
import RecallCore
import Testing
import os

@testable import RecallScreen

private enum CaptureFailure: Error { case startup }

private final class Hold: Sendable {
    private struct State {
        var isOpen = false
        var waiting: [CheckedContinuation<Void, Never>] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func wait() async {
        await withCheckedContinuation { continuation in
            let ready = state.withLock { state in
                if !state.isOpen { state.waiting.append(continuation) }
                return state.isOpen
            }
            if ready { continuation.resume() }
        }
    }

    func open() {
        let waiting = state.withLock { state in
            state.isOpen = true
            defer { state.waiting = [] }
            return state.waiting
        }
        for continuation in waiting { continuation.resume() }
    }
}

private final class TestDisplayStream: CapturedDisplay {
    struct Counts: Equatable {
        var starts = 0
        var retirements = 0
        var stops = 0
        var completions = 0
        var rests = 0
    }

    let displayID: UInt32
    private let counter = OSAllocatedUnfairLock(initialState: Counts())
    private let finishStart = Hold()
    private let finishStop = Hold()
    private let fails: Bool

    init(_ id: UInt32, fails: Bool = false, holdStart: Bool = false, holdStop: Bool = false) {
        displayID = id
        self.fails = fails
        if !holdStart { resumeStart() }
        if !holdStop { resumeStop() }
    }

    var counts: Counts { counter.withLock { $0 } }

    func start() async throws {
        counter.withLock { $0.starts += 1 }
        await finishStart.wait()
        if fails { throw CaptureFailure.startup }
    }

    func retire() { counter.withLock { $0.retirements += 1 } }

    func stop() async {
        counter.withLock {
            if $0.retirements != 1 { Issue.record("A display was still delivering during stop") }
            $0.stops += 1
        }
        await finishStop.wait()
        counter.withLock { $0.completions += 1 }
    }

    func resumeStart() { finishStart.open() }
    func resumeStop() { finishStop.open() }

    func rest(_ resting: Bool) async { counter.withLock { $0.rests += 1 } }
    func update(_ filter: SCContentFilter) async -> Bool { false }
    func takeTicketDenial() -> Bool { false }
    func steadyCounts() -> SteadyCounts? { nil }
}

@Suite(.timeLimit(.minutes(1))) struct DisplayTeardownTests {
    @Test func failedDisplayStartupRetiresEveryRegisteredOutput() async throws {
        let source = ScreenCaptureFrameSource()
        let running = TestDisplayStream(1)
        let failed = TestDisplayStream(2, fails: true)
        try await source.startDisplay(running)
        await #expect(throws: CaptureFailure.startup) { try await source.startDisplay(failed) }
        for display in [running, failed] {
            #expect(
                display.counts
                    == TestDisplayStream.Counts(starts: 1, retirements: 1, stops: 1, completions: 1)
            )
        }
    }

    @Test func stalledDisplayCannotDelayTheOthersOrStartAReplacement() async throws {
        let source = ScreenCaptureFrameSource(deadline: CaptureDeadline(stop: .seconds(300)))
        let stalled = TestDisplayStream(1, holdStop: true)
        let other = TestDisplayStream(2)
        defer { stalled.resumeStop() }
        try await source.startDisplay(stalled)
        try await source.startDisplay(other)
        let stopping = Task { await source.stop() }
        try await waitUntil(within: 5) {
            stalled.counts.stops == 1 && other.counts.completions == 1
        }
        #expect(stalled.counts.retirements == 1)
        #expect(other.counts.retirements == 1)
        #expect(stalled.counts.completions == 0)
        let tooSoon = TestDisplayStream(3)
        await #expect(throws: CancellationError.self) { try await source.startDisplay(tooSoon) }
        #expect(tooSoon.counts.starts == 0)
        #expect(tooSoon.counts.retirements == 1)
        let repeatStop = Task { await source.stop() }
        stalled.resumeStop()
        await stopping.value
        await repeatStop.value
        #expect(stalled.counts.stops == 1)
        #expect(other.counts.stops == 1)
        let fresh = TestDisplayStream(1)
        try await source.startDisplay(fresh)
        await source.stop()
        #expect(fresh.counts.completions == 1)
    }

    @Test func aStopThatIsNeverAnsweredIsGivenUpAndANewDisplayCanStart() async throws {
        let source = ScreenCaptureFrameSource(
            deadline: CaptureDeadline(stop: .seconds(5))
        )
        let stuck = TestDisplayStream(1, holdStop: true)
        defer { stuck.resumeStop() }
        try await source.startDisplay(stuck)
        await source.stop()
        #expect(stuck.counts.retirements == 1)
        #expect(stuck.counts.completions == 0)

        let fresh = TestDisplayStream(1)
        try await source.startDisplay(fresh)
        stuck.resumeStop()
        try await waitUntil { stuck.counts.completions == 1 }
        #expect(fresh.counts.retirements == 0)
        await source.stop()
        #expect(fresh.counts.completions == 1)
    }

    @Test func aStartThatIsNeverAnsweredFailsAndRetiresEveryDisplay() async throws {
        let source = ScreenCaptureFrameSource(
            deadline: CaptureDeadline(start: .seconds(5), stop: .seconds(5))
        )
        let running = TestDisplayStream(1)
        let stuck = TestDisplayStream(2, holdStart: true)
        defer { stuck.resumeStart() }
        try await source.startDisplay(running)
        await #expect(throws: FrameSourceError.notAnswering) {
            try await source.startDisplay(stuck)
        }
        #expect(running.counts.retirements == 1)
        #expect(running.counts.completions == 1)
        #expect(stuck.counts.retirements == 1)

        let fresh = TestDisplayStream(2)
        try await source.startDisplay(fresh)
        stuck.resumeStart()
        try await Task.sleep(for: .milliseconds(200))
        #expect(fresh.counts.retirements == 0)
        #expect(stuck.counts.retirements == 1)
        await source.stop()
    }

    @Test func theFirstStartsAfterAnInterruptionAreGivenUpSoonerThanLaterOnes() async throws {
        let source = ScreenCaptureFrameSource(
            deadline: CaptureDeadline(
                start: .seconds(300),
                stop: .seconds(300),
                startsAfterInterruption: [.milliseconds(300), .milliseconds(600)],
                stopAfterInterruption: .milliseconds(300)
            )
        )
        let old = TestDisplayStream(1, holdStop: true)
        defer { old.resumeStop() }
        try await source.startDisplay(old)
        await source.interrupted(nil)
        await source.stop()
        #expect(old.counts.retirements == 1)

        for _ in 0..<2 {
            let stuck = TestDisplayStream(1, holdStart: true)
            defer { stuck.resumeStart() }
            await #expect(throws: FrameSourceError.notAnswering) {
                try await source.startDisplay(stuck)
            }
            #expect(stuck.counts.retirements == 1)
        }

        let slow = TestDisplayStream(1, holdStart: true)
        defer { slow.resumeStart() }
        let starting = Task { try await source.startDisplay(slow) }
        try await Task.sleep(for: .seconds(2))
        #expect(slow.counts.retirements == 0)
        slow.resumeStart()
        try await starting.value
        #expect(slow.counts.retirements == 0)
        await source.stop()
        #expect(slow.counts.completions == 1)
    }

    @Test func aWindowCheckThatIsNeverAnsweredReportsTheStreamStoppedOnce() async throws {
        let source = ScreenCaptureFrameSource(
            deadline: CaptureDeadline(refresh: .milliseconds(100))
        )
        let reports = OSAllocatedUnfairLock(initialState: [String]())
        let display = TestDisplayStream(1)
        try await source.startDisplay(display)
        let flow = makeFlow()
        let plan = CaptureFilterPlan(includedProcessIDs: [11], exceptedWindowIDs: [])
        await source.beginFlow(flow, plan: plan, displays: [1])
        await source.reportStops { reason in reports.withLock { $0.append(reason) } }
        let hold = Hold()
        defer { hold.open() }
        let refresher = await source.makeRefresher(for: flow) { _, _ in
            await hold.wait()
            throw CancellationError()
        }
        let refreshing = Task { await refresher.request() }
        try await waitUntil { !reports.withLock { $0.isEmpty } }
        try await Task.sleep(for: .milliseconds(300))
        #expect(reports.withLock { $0 } == ["macOS stopped answering"])
        hold.open()
        await refreshing.value
        await source.stop()
    }

    @Test func lateDisplayStartupCannotStopItsReplacement() async throws {
        let source = ScreenCaptureFrameSource()
        let old = TestDisplayStream(1, holdStart: true)
        defer { old.resumeStart() }
        let starting = Task { try await source.startDisplay(old) }
        try await waitUntil(within: 5) { old.counts.starts == 1 }
        await source.stop()
        let replacement = TestDisplayStream(1)
        try await source.startDisplay(replacement)
        old.resumeStart()
        await #expect(throws: CancellationError.self) { try await starting.value }
        #expect(old.counts.retirements == 1)
        #expect(replacement.counts.retirements == 0)
        await source.stop()
        #expect(replacement.counts.retirements == 1)
    }

    @Test func retiringSurveyCannotPopulateTheNextCapture() async throws {
        let source = ScreenCaptureFrameSource()
        let retired = await source.captureSurvey()
        let stalled = TestDisplayStream(1, holdStop: true)
        defer { stalled.resumeStop() }
        try await source.startDisplay(stalled)
        let closing = Task { await source.stop() }
        try await waitUntil(within: 5) { stalled.counts.stops == 1 }
        let replacement = await source.captureSurvey()
        #expect(retired.records !== replacement.records)
        stalled.resumeStop()
        await closing.value
        let next = await source.captureSurvey()
        #expect(next.records !== retired.records)
        #expect(next.records === replacement.records)
    }

    private func makeFlow() -> FrameFlow {
        FrameFlow(
            maxFramesPerSecond: 1,
            displays: 1,
            exclusions: .defaults,
            ledger: FrameLedger(),
            listWindows: { [] }
        )
    }

    @Test func aPictureThatArrivesDuringAPauseIsNotHeldForAfterResume() async throws {
        let source = ScreenCaptureFrameSource()
        let flow = makeFlow()
        let plan = CaptureFilterPlan(includedProcessIDs: [11], exceptedWindowIDs: [])
        await source.beginFlow(flow, plan: plan, displays: [1])
        let paused = OSAllocatedUnfairLock(initialState: true)
        let deliver = await source.gated(
            flow: flow,
            displayFrame: CGRect(x: 0, y: 0, width: 640, height: 360),
            arrival: ArrivalBlock(isBlocked: { paused.withLock { $0 } })
        )
        deliver(squareFrame(x: 0, at: 1))
        #expect(flow.held.count == 0)
        #expect(flow.ledger.snapshot.received == 1)
        paused.withLock { $0 = false }
        deliver(squareFrame(x: 20, at: 2))
        #expect(flow.held.count == 1)
        await source.stop()
    }

    @Test func queuedSurveyCannotAdoptAReplacementDuringStartup() async throws {
        let source = ScreenCaptureFrameSource()
        let old = makeFlow()
        let current = makeFlow()
        let plan = CaptureFilterPlan(includedProcessIDs: [11], exceptedWindowIDs: [])
        await source.beginFlow(old, plan: plan, displays: [1])
        try await source.startDisplay(TestDisplayStream(1))
        let release = AsyncStream<Void>.makeStream()
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        defer { release.continuation.finish() }
        let events = await source.makeRefresher(for: old) { _, _ in
            attempts.withLock { $0 += 1 }
            for await _ in release.stream {}
            throw CancellationError()
        }
        let first = Task { await events.request() }
        try await waitUntil(within: 5) { attempts.withLock { $0 == 1 } }
        await events.request()
        await source.stop()
        await source.beginFlow(current, plan: plan, displays: [1])
        let replacement = TestDisplayStream(1, holdStart: true)
        defer { replacement.resumeStart() }
        let opening = Task { try await source.startDisplay(replacement) }
        try await waitUntil(within: 5) { replacement.counts.starts == 1 }
        let began = await source.lastSurveyAt
        release.continuation.finish()
        await first.value
        await events.request()
        #expect(attempts.withLock { $0 } == 1)
        #expect(await source.lastSurveyAt == began)
        replacement.resumeStart()
        try await opening.value
        let fresh = await source.makeRefresher(for: current) { _, _ in
            attempts.withLock { $0 += 1 }
            throw CancellationError()
        }
        await fresh.request()
        #expect(attempts.withLock { $0 } == 2)
        await source.stop()
    }

    @Test func staleAndCancelledRefreshCannotRestTheNextCapture() async throws {
        let source = ScreenCaptureFrameSource()
        let old = makeFlow()
        let current = makeFlow()
        let plan = CaptureFilterPlan(includedProcessIDs: [11], exceptedWindowIDs: [])
        await source.beginFlow(old, plan: plan, displays: [1])
        await source.stop()
        await source.beginFlow(current, plan: plan, displays: [1])
        let display = TestDisplayStream(1)
        try await source.startDisplay(display)
        await source.periodicRefresh(for: old, resting: true)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await source.periodicRefresh(for: current, resting: true)
        }
        await cancelled.value
        #expect(display.counts.rests == 0)
        await source.periodicRefresh(for: current, resting: true)
        #expect(display.counts.rests == 1)
        await source.stop()
    }
}
