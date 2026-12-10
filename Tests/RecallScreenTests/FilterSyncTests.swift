import CoreGraphics
import Foundation
import RecallCore
import Testing

@testable import RecallScreen

private final class FakeStream: @unchecked Sendable {
    private let lock = NSLock()
    private var failuresLeft: Int
    private var plans: [UInt32: CaptureFilterPlan] = [:]
    private var tries = 0
    private var target: CaptureFilterPlan?

    init(failures: Int) {
        failuresLeft = failures
    }

    func aim(at plan: CaptureFilterPlan) {
        lock.withLock { target = plan }
    }

    func update(_ display: UInt32) -> Bool {
        lock.withLock {
            tries += 1
            guard failuresLeft == 0 else {
                if failuresLeft > 0 { failuresLeft -= 1 }
                return false
            }
            plans[display] = target
            return true
        }
    }

    var attempts: Int { lock.withLock { tries } }

    func plan(on display: UInt32) -> CaptureFilterPlan? {
        lock.withLock { plans[display] }
    }
}

private let shown = CGRect(x: 0, y: 0, width: 1_000, height: 700)

private func openGate() -> CaptureGate {
    CaptureGate(exclusions: .defaults, listWindows: { [] })
}

private func plan(leavingOut windows: Set<UInt32>) -> CaptureFilterPlan {
    CaptureFilterPlan(includedProcessIDs: [10], exceptedWindowIDs: windows)
}

private func sync(
    _ state: inout FilterSync,
    to target: CaptureFilterPlan,
    at now: ContinuousClock.Instant,
    stream: FakeStream,
    gate: CaptureGate,
    displays: [UInt32] = [1, 2]
) async -> FilterSync.Outcome {
    stream.aim(at: target)
    return await state.sync(
        to: target,
        displays: displays,
        now: now,
        gate: gate,
        exclusions: .defaults,
        apply: { stream.update($0) }
    )
}

@Test func aFilterUpdateThatFailsIsRetriedWithBackoffAndOpensTheGateOnSuccess() async {
    let stream = FakeStream(failures: 3)
    let gate = openGate()
    let first = plan(leavingOut: [])
    let second = plan(leavingOut: [7])
    var state = FilterSync()
    state.started(on: [1, 2], plan: first)
    gate.filterApplied(first, exclusions: .defaults)
    let start = ContinuousClock.now
    var outcomes: [FilterSync.Outcome] = []
    for offset in [0, 0.1, 0.6, 1.0, 1.7, 3.7, 3.8] {
        let now = start + .milliseconds(Int(offset * 1_000))
        outcomes.append(await sync(&state, to: second, at: now, stream: stream, gate: gate))
        if outcomes.last != .applied(tightened: true) && outcomes.last != .unchanged {
            #expect(!gate.allowsFrame(onDisplayAt: shown))
            #expect(state.note == FilterSync.failureNote)
        }
    }
    #expect(
        outcomes == [
            .failed(retryIn: .milliseconds(500), tightened: true), .waiting(tightened: true),
            .failed(retryIn: .seconds(1), tightened: true), .waiting(tightened: true),
            .applied(tightened: true), .unchanged, .unchanged,
        ]
    )
    #expect(gate.allowsFrame(onDisplayAt: shown))
    #expect(state.note == nil)
    #expect(stream.plan(on: 1) == second)
    #expect(stream.plan(on: 2) == second)
}

@Test func aRetryThatSucceedsWithTheSamePlanAsBeforeStillClearsTheFailure() async {
    let stream = FakeStream(failures: 1)
    let gate = openGate()
    let first = plan(leavingOut: [])
    var state = FilterSync()
    state.started(on: [1, 2], plan: first)
    gate.filterApplied(first, exclusions: .defaults)
    let start = ContinuousClock.now
    let failed = await sync(
        &state,
        to: plan(leavingOut: [7]),
        at: start,
        stream: stream,
        gate: gate
    )
    #expect(failed == .failed(retryIn: .milliseconds(500), tightened: true))
    #expect(!gate.allowsFrame(onDisplayAt: shown))
    let back = await sync(&state, to: first, at: start + .seconds(1), stream: stream, gate: gate)
    #expect(back == .applied(tightened: false))
    #expect(gate.allowsFrame(onDisplayAt: shown))
    #expect(state.note == nil)
}

@Test func everyDisplayEndsOnTheSamePlanAfterOneDisplayFailed() async {
    let stream = FakeStream(failures: 1)
    let gate = openGate()
    let first = plan(leavingOut: [])
    let second = plan(leavingOut: [7])
    var state = FilterSync()
    state.started(on: [1, 2], plan: first)
    let start = ContinuousClock.now
    _ = await sync(&state, to: second, at: start, stream: stream, gate: gate)
    #expect(stream.plan(on: 1) == nil)
    #expect(stream.plan(on: 2) == second)
    #expect(state.behind(second, displays: [1, 2]) == [1])
    let retried = await sync(
        &state,
        to: second,
        at: start + .seconds(1),
        stream: stream,
        gate: gate
    )
    #expect(retried == .applied(tightened: true))
    #expect(stream.attempts == 3)
    #expect(stream.plan(on: 1) == second)
}

@Test func aFilterThatNeverUpdatesKeepsRecordingStoppedAndSaysSo() async {
    let stream = FakeStream(failures: -1)
    let gate = openGate()
    let first = plan(leavingOut: [])
    var state = FilterSync()
    state.started(on: [1, 2], plan: first)
    gate.filterApplied(first, exclusions: .defaults)
    var now = ContinuousClock.now
    var delays: [Duration] = []
    for _ in 0..<9 {
        let outcome = await sync(
            &state,
            to: plan(leavingOut: [7]),
            at: now,
            stream: stream,
            gate: gate
        )
        guard case .failed(let delay, _) = outcome else {
            Issue.record("expected a failure, got \(outcome)")
            return
        }
        delays.append(delay)
        now += delay
        #expect(!gate.allowsFrame(onDisplayAt: shown))
        #expect(state.note == "the screen filter could not be updated, retrying")
    }
    #expect(delays == FilterSync.retryDelays + [.seconds(15), .seconds(15), .seconds(15)])
}

private final class GateWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [Bool] = []

    func note(_ open: Bool) {
        lock.withLock { seen.append(open) }
    }

    var openDuringApply: [Bool] { lock.withLock { seen } }
}

@Test func aNewAppWithNothingToLeaveOutWidensTheFilterWithoutClosingTheGate() async {
    let gate = openGate()
    let first = plan(leavingOut: [5])
    var wider = first
    wider.includedProcessIDs.insert(11)
    var state = FilterSync()
    state.started(on: [1, 2], plan: first)
    gate.filterApplied(first, exclusions: .defaults)
    let watch = GateWatch()
    let outcome = await state.sync(
        to: wider,
        displays: [1, 2],
        now: ContinuousClock.now,
        gate: gate,
        exclusions: .defaults
    ) { _ in
        watch.note(gate.allowsFrame(onDisplayAt: shown))
        return true
    }
    #expect(outcome == .applied(tightened: false))
    #expect(watch.openDuringApply == [true, true])
    #expect(gate.allowsFrame(onDisplayAt: shown))
}

@Test func anAppThatQuitLeavesTheStreamFilterAlone() async {
    let gate = openGate()
    var first = plan(leavingOut: [5])
    first.includedProcessIDs.insert(11)
    var narrower = first
    narrower.includedProcessIDs.remove(11)
    var state = FilterSync()
    state.started(on: [1, 2], plan: first)
    gate.filterApplied(first, exclusions: .defaults)
    let stream = FakeStream(failures: 0)
    let outcome = await sync(&state, to: narrower, at: .now, stream: stream, gate: gate)
    #expect(outcome == .adopted)
    #expect(stream.attempts == 0)
    #expect(gate.allowsFrame(onDisplayAt: shown))
    let again = await sync(&state, to: narrower, at: .now, stream: stream, gate: gate)
    #expect(again == .unchanged)
}

@Test func aWideningUpdateThatFailsKeepsTheGateOpenAndRetries() async {
    let stream = FakeStream(failures: 1)
    let gate = openGate()
    let first = plan(leavingOut: [5])
    var wider = first
    wider.includedProcessIDs.insert(11)
    var state = FilterSync()
    state.started(on: [1, 2], plan: first)
    gate.filterApplied(first, exclusions: .defaults)
    let start = ContinuousClock.now
    let failed = await sync(&state, to: wider, at: start, stream: stream, gate: gate)
    #expect(failed == .failed(retryIn: .milliseconds(500), tightened: false))
    #expect(gate.allowsFrame(onDisplayAt: shown))
    let waiting = await sync(&state, to: wider, at: start, stream: stream, gate: gate)
    #expect(waiting == .waiting(tightened: false))
    #expect(gate.allowsFrame(onDisplayAt: shown))
    let retried = await sync(&state, to: wider, at: start + .seconds(1), stream: stream, gate: gate)
    #expect(retried == .applied(tightened: false))
    #expect(state.note == nil)
}

@Test func aNewAppThatBringsAWindowToLeaveOutStillClosesTheGate() async {
    let gate = openGate()
    let first = plan(leavingOut: [5])
    var tighter = first
    tighter.includedProcessIDs.insert(11)
    tighter.exceptedWindowIDs.insert(9)
    var state = FilterSync()
    state.started(on: [1, 2], plan: first)
    gate.filterApplied(first, exclusions: .defaults)
    let watch = GateWatch()
    let outcome = await state.sync(
        to: tighter,
        displays: [1, 2],
        now: ContinuousClock.now,
        gate: gate,
        exclusions: .defaults
    ) { _ in
        watch.note(gate.allowsFrame(onDisplayAt: shown))
        return true
    }
    #expect(outcome == .applied(tightened: true))
    #expect(watch.openDuringApply == [false, false])
}
