import CoreGraphics
import Foundation
import RecallCore
import ScreenCaptureKit
import Testing

@testable import RecallScreen

private let display = CGRect(x: 0, y: 0, width: 1_000, height: 700)
private let origin = ContinuousClock.now

private func at(_ seconds: Double) -> ContinuousClock.Instant {
    origin + .milliseconds(Int((seconds * 1_000).rounded()))
}

private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var written: [String] = []
    private var time = origin

    func write(_ line: String) {
        lock.withLock { written.append(line) }
    }

    var all: [String] { lock.withLock { written } }

    func set(_ instant: ContinuousClock.Instant) {
        lock.withLock { time = instant }
    }

    var now: ContinuousClock.Instant { lock.withLock { time } }
}

private func makeFlow(
    lines: Lines = Lines(),
    fps: Double = 1,
    reportsSurveyCounts: Bool = false
) -> FrameFlow {
    FrameFlow(
        maxFramesPerSecond: fps,
        displays: 1,
        exclusions: .defaults,
        ledger: FrameLedger(
            reportsSurveyCounts: reportsSurveyCounts,
            now: { lines.now },
            write: { lines.write($0) }
        ),
        listWindows: { [] },
        now: { lines.now }
    )
}

private func frame(at seconds: Double) -> ScreenFrame {
    var frame = squareFrame(x: 10, at: seconds)
    frame.heldAt = at(seconds)
    return frame
}

private func plan(apps: Set<Int32>, leavingOut windows: Set<UInt32> = [7]) -> CaptureFilterPlan {
    CaptureFilterPlan(includedProcessIDs: apps, exceptedWindowIDs: windows)
}

@Test func aSurveySlowerThanTheHoldStillLetsFramesThroughTheLiveWiring() async {
    let lines = Lines()
    let flow = makeFlow(lines: lines)
    let steady = plan(apps: [10])
    await flow.started(plan: steady, displays: [1])
    for second in 0..<30 {
        _ = flow.arrived(frame(at: Double(second) + 0.25), onDisplayAt: display)
    }
    lines.set(at(30))
    let result = await flow.surveyed(startedAt: at(5), plan: steady, displays: [1]) { _ in true }
    #expect(!result.released.isEmpty)
    #expect(result.released.allSatisfy { $0.heldAt <= at(5) })
    let tally = flow.ledger.snapshot
    #expect(tally.received == 30)
    #expect(tally.released == result.released.count)
    #expect(tally.lastSurvey == .seconds(25))
}

@Test func appsComingAndGoingNeverCloseTheGateOrDropFrames() async {
    let lines = Lines()
    let flow = makeFlow(lines: lines)
    await flow.started(plan: plan(apps: [10]), displays: [1])
    let applies = Counter()
    var released = 0
    var time = 0.0
    for round in 0..<12 {
        let apps: Set<Int32> = round.isMultiple(of: 2) ? [10, 20 + Int32(round)] : [10]
        _ = flow.arrived(frame(at: time + 0.1), onDisplayAt: display)
        let startedAt = at(time + 0.5)
        let during = frame(at: time + 1.4)
        lines.set(at(time + 1.5))
        let result = await flow.surveyed(
            startedAt: startedAt,
            plan: plan(apps: apps),
            displays: [1]
        ) { _ in
            applies.add()
            #expect(flow.arrived(during, onDisplayAt: display) == false)
            return true
        }
        released += result.released.count
        time += 2
    }
    let tally = flow.ledger.snapshot
    #expect(tally.dropped == 0)
    #expect(applies.value == 6)
    #expect(released == tally.held - flow.held.count)
    #expect(released >= 12)
}

@Test func aWindowNewlyLeftOutStillClosesTheGateAndSettles() async {
    let lines = Lines()
    let flow = makeFlow(lines: lines)
    await flow.started(plan: plan(apps: [10]), displays: [1])
    _ = flow.arrived(frame(at: 0.1), onDisplayAt: display)
    lines.set(at(1.5))
    let result = await flow.surveyed(
        startedAt: at(0.5),
        plan: plan(apps: [10], leavingOut: [7, 8]),
        displays: [1]
    ) { _ in
        _ = flow.arrived(frame(at: 1.4), onDisplayAt: display)
        return true
    }
    #expect(result.released.isEmpty)
    #expect(result.filterChanged)
    let drops = flow.ledger.snapshot.drops
    #expect(drops[.filterChanging] == 1)
    #expect(drops[.settle] == 1)
}

@Test func aFrameRefusedWhileTheFilterChangesDoesNotAskForAnotherSurvey() async {
    let flow = makeFlow()
    await flow.started(plan: plan(apps: [10]), displays: [1])
    flow.gate.filterChanging()
    #expect(flow.arrived(frame(at: 0.1), onDisplayAt: display) == false)
    #expect(flow.ledger.snapshot.drops == [.filterChanging: 1])
}

@Test func restartingAnIdleSourceCountsTheNewStartupSurvey() async {
    let source = ScreenCaptureFrameSource()
    let steady = plan(apps: [10])
    let first = ContinuousClock.now
    await source.beginFlow(makeFlow(), plan: steady, displays: [1], startedAt: first)
    await source.stop()

    let restart = first + .seconds(120)
    await source.beginFlow(makeFlow(), plan: steady, displays: [1], startedAt: restart)
    let last = await source.lastSurveyAt
    let due = ScreenCaptureFrameSource.surveyDue(resting:heldFrames:sinceLast:)
    #expect(last == restart)
    #expect(!due(true, 0, restart + .seconds(2) - last))
    #expect(due(true, 0, restart + .seconds(60) - last))
}

@Test func screenSurveyTotalsAreOptInAndLocalToTheRecorder() async {
    let source = ScreenCaptureFrameSource()
    let ordinary = makeFlow()
    let marked = makeFlow(reportsSurveyCounts: true)
    let steady = plan(apps: [10])
    for flow in [ordinary, marked] {
        await source.beginFlow(flow, plan: steady, displays: [1])
        let before = flow.ledger.snapshot
        let failed: CaptureFilterPlan? = await source.repeatSurvey(for: flow) { _ in
            throw SurveyError.privateDetail
        }
        #expect(failed == nil)
        _ = await source.repeatSurvey(for: flow) { _ in steady }
        let after = flow.ledger.snapshot
        if flow === ordinary {
            #expect(after == before)
            #expect(after.lines == ["frames: 0 received, 0 held, 0 released, none dropped"])
        } else {
            let expected =
                "screen totals: window list attempts 2, startup filters 0, "
                + "display checks 0, refresh filters 0, updates attempted 0, succeeded 0"
            #expect(after.lines.last == expected)
        }
    }
    let next = makeFlow(reportsSurveyCounts: true)
    #expect(next.ledger.snapshot.surveyCounts == ScreenSurveyCounts())
    await source.stop()
}

@Test func surveyBuildsFiltersOnlyForDisplaysThatNeedAnUpdate() async {
    let lines = Lines()
    let flow = makeFlow(lines: lines, reportsSurveyCounts: true)
    let steady = plan(apps: [10])
    let tighter = plan(apps: [10], leavingOut: [7, 8])
    let displays: [UInt32] = [1, 2]
    let first = Counter()
    let second = Counter()
    await flow.started(plan: steady, displays: displays)

    func survey(_ target: CaptureFilterPlan, failing: UInt32? = nil) async -> FrameFlow.Surveyed {
        await ScreenCaptureFrameSource.updateFilters(
            flow: flow,
            startedAt: lines.now,
            plan: target,
            displays: displays,
            makeFilter: { id in
                (id == 1 ? first : second).add()
                return SCContentFilter()
            },
            update: { id, _ in id != failing }
        )
    }

    for _ in 0..<10 {
        lines.set(lines.now + ScreenCaptureFrameSource.restingSurveyGap)
        let result = await survey(steady)
        #expect(!result.filterChanged)
    }
    #expect(first.value == 0)
    #expect(second.value == 0)
    #expect(flow.ledger.snapshot.surveyCounts == ScreenSurveyCounts(displayChecks: 20))

    let failed = await survey(tighter, failing: 1)
    #expect(failed.retryIn == .milliseconds(500))
    #expect(first.value == 1)
    #expect(second.value == 1)
    #expect(!flow.gate.allowsFrame(onDisplayAt: display))

    lines.set(lines.now + .milliseconds(500))
    let retry = await survey(tighter)
    #expect(retry.filterChanged)
    #expect(first.value == 2)
    #expect(second.value == 1)
    #expect(
        flow.ledger.snapshot.surveyCounts
            == ScreenSurveyCounts(
                displayChecks: 24,
                filtersBuilt: 3,
                updatesAttempted: 3,
                updatesSucceeded: 2
            )
    )
    #expect(flow.gate.allowsFrame(onDisplayAt: display))
}

@Test func noSurveyRunsWhileAFailedFilterUpdateWaitsToRetry() async {
    let lines = Lines()
    let flow = makeFlow(lines: lines)
    await flow.started(plan: plan(apps: [10]), displays: [1])
    #expect(await flow.maySurvey)
    let failed = await flow.surveyed(
        startedAt: at(0),
        plan: plan(apps: [10], leavingOut: [7, 8]),
        displays: [1]
    ) { _ in false }
    #expect(failed.retryIn == .milliseconds(500))
    lines.set(at(0.4))
    #expect(await !flow.maySurvey)
    lines.set(at(0.5))
    #expect(await flow.maySurvey)
    _ = await flow.surveyed(
        startedAt: at(0.5),
        plan: plan(apps: [10], leavingOut: [7, 8]),
        displays: [1]
    ) { _ in true }
    lines.set(at(0.6))
    #expect(await flow.maySurvey)
}

@Test(arguments: [false, true])
func recoveringBeforeTheFilterRetryCancelsIt(reverted: Bool) async throws {
    let lines = Lines()
    let flow = makeFlow(lines: lines)
    let original = plan(apps: [10])
    let tighter = plan(apps: [10], leavingOut: [7, 8])
    await flow.started(plan: original, displays: [1])
    let source = ScreenCaptureFrameSource()

    func survey(_ target: CaptureFilterPlan, succeeds: Bool) async -> Task<Void, Never>? {
        var result = await flow.surveyed(startedAt: lines.now, plan: target, displays: [1]) { _ in
            succeeds
        }
        if result.retryIn != nil { result.retryIn = .seconds(3_600) }
        return await source.updateRetry(after: result)
    }

    let retry = try #require(await survey(tighter, succeeds: false))
    lines.set(at(0.4))
    let waiting = await survey(tighter, succeeds: false)
    #expect(waiting == retry)
    #expect(!retry.isCancelled)
    lines.set(at(0.6))
    let pending = await survey(reverted ? original : tighter, succeeds: true)
    #expect(retry.isCancelled)
    #expect(pending == nil)
    await source.stop()
}

@Test(arguments: [false, true])
func aFiredRetryKeepsTheNextSurveyWarning(failedAgain: Bool) async throws {
    let source = ScreenCaptureFrameSource()
    let flow = makeFlow()
    await source.beginFlow(flow, plan: plan(apps: [10]), displays: [1])
    let runs = Counter()
    await source.coalesceRefreshes {
        runs.add()
        if runs.value == 1 {
            await source.refresh()
            let result = FrameFlow.Surveyed(
                retryIn: failedAgain ? .seconds(3_600) : nil,
                filterChanged: !failedAgain
            )
            await source.updateRetry(after: result)
        } else {
            let _: CaptureFilterPlan? = await source.repeatSurvey(for: flow) { _ in
                throw SurveyError.privateDetail
            }
        }
    }
    let retry = try #require(await source.updateRetry(after: .init(retryIn: .zero)))
    await retry.value
    #expect(runs.value == 2)
    #expect(await source.leftOutNote() == "window survey failed, exclusions may be out of date")
    await source.stop()
}

@Test func aCancelledTimerCannotClearItsReplacement() async throws {
    func replace(on source: isolated ScreenCaptureFrameSource) async throws {
        source.coalesceRefreshes { Issue.record("Stale retry") }
        let old = source.updateRetry(after: .init(retryIn: .zero))
        let next = source.updateRetry(after: .init(retryIn: .seconds(3_600)))
        await old?.value
        let replacement = try #require(next)
        #expect(!replacement.isCancelled)
        await source.stop()
        #expect(replacement.isCancelled)
    }
    try await replace(on: ScreenCaptureFrameSource())
}

@Test func aStopAndStartDuringASurveyKeepTheNewSessionsPlan() async {
    let flow = makeFlow()
    await flow.started(plan: plan(apps: [10]), displays: [1])
    let restarted = plan(apps: [30], leavingOut: [9])
    let result = await flow.surveyed(
        startedAt: at(0),
        plan: plan(apps: [10], leavingOut: [7, 8]),
        displays: [1]
    ) { _ in
        await flow.stopped()
        await flow.started(plan: restarted, displays: [1])
        return true
    }
    #expect(result.released.isEmpty && !result.filterChanged)
    #expect(await flow.plan == restarted)
    #expect(flow.gate.verdict(onDisplayAt: display) == .allowed(FilterInEffect(restarted)))
    let applies = Counter()
    _ = await flow.surveyed(startedAt: at(1), plan: restarted, displays: [1]) { _ in
        applies.add()
        return true
    }
    #expect(applies.value == 0)
}

@Test func theLedgerLogsAtMostOnceASecondWithCountsOnly() {
    let lines = Lines()
    let ledger = FrameLedger(now: { lines.now }, write: { lines.write($0) })
    ledger.released(2)
    ledger.dropped(.filterChanging, count: 3)
    lines.set(at(0.5))
    ledger.dropped(.holdFull)
    lines.set(at(1.2))
    ledger.released(1)
    #expect(
        lines.all == [
            "visual frames: 2 released",
            "visual frames: 1 released, 4 dropped (3 filter changing, 1 hold full)",
        ]
    )
    #expect(
        ledger.snapshot.lines == [
            "frames: 0 received, 0 held, 3 released, dropped 3 filter changing, 1 hold full"
        ]
    )
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func add() {
        lock.withLock { count += 1 }
    }

    var value: Int { lock.withLock { count } }
}

@Test func theSurveyLineShowsALongWaitAndASlowSurveyIsLoggedByPhase() {
    let lines = Lines()
    let ledger = FrameLedger(now: { lines.now }, write: { lines.write($0) })
    ledger.surveys.begin()
    ledger.surveys.finish()
    ledger.surveyTook(.milliseconds(100))
    lines.set(at(9.7))
    ledger.surveys.begin()
    ledger.surveys.phase("window list")
    lines.set(at(9.8))
    ledger.surveys.phase("reading windows")
    lines.set(at(13.8))
    ledger.surveys.finish()
    lines.set(at(15))
    ledger.surveys.begin(afterWaiting: false)
    ledger.surveys.phase("filter update")
    lines.set(at(21))

    #expect(
        lines.all == [
            "visual filter survey: none started for 9.7 s",
            "visual filter survey took 4.1 s (window list 0.1 s, reading windows 4.0 s)",
        ]
    )
    #expect(
        ledger.snapshot.lines.last
            == "filter surveys: last took 0.1 s, longest 0.1 s, longest wait for one 9.7 s, "
            + "one running for 6.0 s (filter update)"
    )
}

private enum SurveyError: Error {
    case privateDetail
}

@Test func aFailedWindowSurveyWarnsUntilRecoveryWithoutReleasingFrames() async {
    let source = ScreenCaptureFrameSource()
    let flow = makeFlow()
    let steady = plan(apps: [10])
    await source.beginFlow(flow, plan: steady, displays: [1])
    _ = await source.repeatSurvey(for: flow) { _ in steady }
    #expect(await source.leftOutNote() == nil)
    _ = flow.arrived(frame(at: 0.1), onDisplayAt: display)

    let failed: CaptureFilterPlan? = await source.repeatSurvey(for: flow) { _ in
        throw SurveyError.privateDetail
    }
    #expect(failed == nil)
    #expect(await source.leftOutNote() == "window survey failed, exclusions may be out of date")
    #expect(flow.held.count == 1)
    #expect(flow.ledger.snapshot.released == 0)

    let recovered = await source.repeatSurvey(for: flow) { _ in steady }
    #expect(recovered == steady)
    #expect(await source.leftOutNote() == nil)
    await source.stop()
}

@Test func aSurveyWarningKeepsTheFilterAndWindowNotes() async throws {
    let source = ScreenCaptureFrameSource()
    let flow = makeFlow()
    var initial = plan(apps: [10])
    initial.videoDoubts = [.noAccessibility]
    await source.beginFlow(flow, plan: initial, displays: [1])
    let tighter = plan(apps: [10], leavingOut: [7, 8])
    _ = await flow.surveyed(startedAt: at(0), plan: tighter, displays: [1]) { _ in false }
    let existing = try #require(await source.leftOutNote())
    #expect(existing.contains(FilterSync.failureNote))
    #expect(existing.contains("Accessibility is not granted"))

    let _: CaptureFilterPlan? = await source.repeatSurvey(for: flow) { _ in
        throw SurveyError.privateDetail
    }
    let warning = try #require(await source.leftOutNote())
    #expect(warning.contains("window survey failed"))
    #expect(warning.contains(existing))
    _ = await source.repeatSurvey(for: flow) { _ in tighter }
    #expect(await source.leftOutNote() == existing)
    await source.stop()
}

@Test(arguments: [true, false])
func lateWindowSurveyResultsCannotChangeReplacementStatus(oldSucceeded: Bool) async {
    let source = ScreenCaptureFrameSource()
    let old = makeFlow()
    let replacement = makeFlow()
    let steady = plan(apps: [10])
    await source.beginFlow(old, plan: steady, displays: [1])
    let stale = await source.repeatSurvey(for: old) { source in
        await source.stop()
        await source.beginFlow(replacement, plan: steady, displays: [2])
        if oldSucceeded {
            let _: CaptureFilterPlan? = await source.repeatSurvey(for: replacement) { _ in
                throw SurveyError.privateDetail
            }
            return steady
        }
        throw SurveyError.privateDetail
    }
    #expect(stale == nil)
    let note = await source.leftOutNote()
    #expect((note != nil) == oldSucceeded)
    await source.stop()
    #expect(await source.leftOutNote() == nil)
}

@Test func cancelledWindowSurveyFailureDoesNotRaiseAWarning() async {
    let source = ScreenCaptureFrameSource()
    let flow = makeFlow()
    await source.beginFlow(flow, plan: plan(apps: [10]), displays: [1])
    let result = await Task {
        await source.repeatSurvey(for: flow) { _ -> CaptureFilterPlan in
            withUnsafeCurrentTask { $0?.cancel() }
            try Task.checkCancellation()
            return plan(apps: [10])
        }
    }.value
    #expect(result == nil)
    #expect(await source.leftOutNote() == nil)
    await source.stop()
}

@Test func cancelledWindowSurveySuccessKeepsTheWarningAndReturnsThePlan() async throws {
    let source = ScreenCaptureFrameSource()
    let flow = makeFlow()
    let steady = plan(apps: [10])
    await source.beginFlow(flow, plan: steady, displays: [1])
    let _: CaptureFilterPlan? = await source.repeatSurvey(for: flow) { _ in
        throw SurveyError.privateDetail
    }
    let warning = try #require(await source.leftOutNote())
    let result = await Task {
        await source.repeatSurvey(for: flow) { _ in
            withUnsafeCurrentTask { $0?.cancel() }
            return steady
        }
    }.value
    #expect(result == steady)
    #expect(await source.leftOutNote() == warning)
    await source.stop()
}
