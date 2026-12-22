import CoreGraphics
import Foundation
import RecallCore
import Testing
import os

@testable import RecallScreen

private let screen = CGRect(x: 0, y: 0, width: 1_000, height: 700)

private final class Bench: Sendable {
    struct State {
        var passed: Duration = .zero
        var taken: [ExtraScreenshots.Kind: Int] = [:]
        var asked: [ExtraScreenshots.Kind] = []
        var waiting: [ExtraScreenshots.Answer] = []
        var lines: [String] = []
    }

    let state = OSAllocatedUnfairLock(initialState: State())
    let start = ContinuousClock.now
    let suspendingStart = SuspendingClock.now
    let answersAtOnce: Bool

    init(answersAtOnce: Bool = true) { self.answersAtOnce = answersAtOnce }

    var time: ContinuousClock.Instant { start + state.withLock { $0.passed } }
    var asked: [ExtraScreenshots.Kind] { state.withLock { $0.asked } }
    var lines: [String] { state.withLock { $0.lines } }

    func pass(_ duration: Duration) { state.withLock { $0.passed += duration } }

    func times() -> ScreenshotTimes {
        ScreenshotTimes(
            now: { self.suspendingStart + self.state.withLock { $0.passed } },
            write: { line in self.state.withLock { $0.lines.append(line) } }
        )
    }

    var count: ExtraScreenshots.Count {
        ExtraScreenshots.Count(
            taken: { kind in self.state.withLock { $0.taken[kind] ?? 0 } },
            save: { kind, number in self.state.withLock { $0.taken[kind] = number } }
        )
    }

    func extras(_ times: ScreenshotTimes) -> ExtraScreenshots {
        ExtraScreenshots(times: times, count: count, now: { self.time })
    }

    func answer(after duration: Duration = .zero) {
        pass(duration)
        let waiting = state.withLock { state in
            defer { state.waiting = [] }
            return state.waiting
        }
        for answer in waiting { answer(true) }
    }

    func change(
        _ extras: ExtraScreenshots,
        _ times: ScreenshotTimes,
        kind: ExtraScreenshots.Kind? = .newFilter,
        checkFrom: ContinuousClock.Instant? = nil,
        lasting: Bool = true
    ) async {
        let change = times.changeStarted()
        await extras.during(
            checkFrom: checkFrom ?? time,
            sleep: { duration in
                self.pass(duration)
                if !lasting { times.changeEnded(change) }
            },
            kind: { kind },
            ask: { kind in
                { answer in
                    self.state.withLock { $0.asked.append(kind) }
                    if self.answersAtOnce {
                        answer(true)
                    } else {
                        self.state.withLock { $0.waiting.append(answer) }
                    }
                }
            }
        )
        if lasting { times.changeEnded(change) }
    }
}

@Test func anExtraScreenshotIsTimedApartFromTheUsualOnes() async {
    let bench = Bench(answersAtOnce: false)
    let times = bench.times()
    let extras = bench.extras(times)
    await bench.change(extras, times)
    bench.answer(after: .milliseconds(80))
    bench.pass(.seconds(120))
    await bench.change(extras, times, kind: .ownWindow)
    bench.answer(after: .milliseconds(40))
    #expect(bench.asked == [.newFilter, .ownWindow])
    #expect(
        bench.lines == [
            "screenshot times: extra with the new filter during a filter change 1 answered, "
                + "middle 80 ms, slowest tenth from 80 ms, longest 80 ms, 0 over 150 ms; "
                + "extra of one Recall window during a filter change 1 answered, "
                + "middle 40 ms, slowest tenth from 40 ms, longest 40 ms, 0 over 150 ms"
        ]
    )
}

@Test func noExtraScreenshotOnceTheChangeIsDoneOrNothingIsAllowed() async {
    let bench = Bench()
    let times = bench.times()
    let extras = bench.extras(times)
    await bench.change(extras, times, lasting: false)
    await bench.change(extras, times, kind: nil)
    #expect(bench.asked.isEmpty)
    #expect(bench.state.withLock { $0.taken.isEmpty })
}

@Test func aCancelledWaitAsksForNothing() async {
    let bench = Bench()
    let times = bench.times()
    let extras = bench.extras(times)
    _ = times.changeStarted()
    await extras.during(
        checkFrom: bench.time,
        sleep: { _ in throw CancellationError() },
        kind: { .newFilter },
        ask: { _ in { _ in Issue.record("asked after the change ended") } }
    )
    #expect(bench.asked.isEmpty)
}

@Test func anythingThatChangesRightBeforeAskingStopsIt() async {
    let bench = Bench()
    let times = bench.times()
    let extras = bench.extras(times)
    let looks = OSAllocatedUnfairLock(initialState: 0)
    let change = times.changeStarted()
    func ask(_ second: @escaping @Sendable () -> ExtraScreenshots.Kind?) async {
        looks.withLock { $0 = 0 }
        await extras.during(
            checkFrom: bench.time,
            sleep: { bench.pass($0) },
            kind: {
                let look = looks.withLock { looks in
                    looks += 1
                    return looks
                }
                return look == 1 ? .newFilter : second()
            },
            ask: { kind in
                { answer in
                    bench.state.withLock { $0.asked.append(kind) }
                    answer(true)
                }
            }
        )
    }
    await ask { nil }
    await ask { .ownWindow }
    await ask {
        extras.waitForNextCheck()
        return .newFilter
    }
    #expect(bench.asked.isEmpty)
    #expect(bench.state.withLock { $0.taken.isEmpty })
    bench.pass(.seconds(1))
    await ask { .newFilter }
    #expect(bench.asked == [.newFilter])
    times.changeEnded(change)
}

@Test func extraScreenshotsAreTenSecondsApart() async {
    let bench = Bench()
    let times = bench.times()
    let extras = bench.extras(times)
    await bench.change(extras, times)
    bench.pass(.seconds(8))
    await bench.change(extras, times)
    #expect(bench.asked.count == 1)
    await bench.change(extras, times)
    #expect(bench.asked.count == 2)
}

@Test func onlyOneExtraScreenshotWaitsAtATime() async {
    let bench = Bench(answersAtOnce: false)
    let times = bench.times()
    let extras = bench.extras(times)
    await bench.change(extras, times)
    bench.pass(.seconds(60))
    await bench.change(extras, times, kind: .ownWindow)
    #expect(bench.asked == [.newFilter])
    bench.answer()
    bench.pass(.seconds(10))
    await bench.change(extras, times, kind: .ownWindow)
    #expect(bench.asked == [.newFilter, .ownWindow])
}

@Test func twentyOfEachIsTheLimitEvenAfterARestart() async {
    let bench = Bench()
    for _ in 0..<5 {
        let times = bench.times()
        let extras = bench.extras(times)
        for kind in ExtraScreenshots.Kind.allCases {
            for _ in 0..<15 {
                bench.pass(.seconds(10))
                await bench.change(extras, times, kind: kind)
            }
        }
    }
    #expect(bench.asked.count { $0 == .newFilter } == 20)
    #expect(bench.asked.count { $0 == .ownWindow } == 20)
}

@Test func nothingIsAskedForUntilACheckThatStartedAfterADeleteOrPause() async {
    let bench = Bench()
    let times = bench.times()
    let extras = bench.extras(times)
    let before = bench.time
    bench.pass(.seconds(1))
    extras.waitForNextCheck()
    await bench.change(extras, times, checkFrom: before)
    #expect(bench.asked.isEmpty)
    bench.pass(.seconds(1))
    await bench.change(extras, times)
    #expect(bench.asked.count == 1)
}

@Test func fourSlowAnswersInARowEndItForGood() async {
    let bench = Bench(answersAtOnce: false)
    let times = bench.times()
    let extras = bench.extras(times)
    for wait in [2, 2, 2, 0, 2, 2, 2, 2] {
        bench.pass(.seconds(10))
        await bench.change(extras, times)
        bench.answer(after: .seconds(wait))
    }
    #expect(bench.asked.count == 8)
    let later = bench.extras(times)
    for kind in ExtraScreenshots.Kind.allCases {
        bench.pass(.seconds(10))
        await bench.change(extras, times, kind: kind)
        await bench.change(later, times, kind: kind)
    }
    #expect(bench.asked.count == 8)
}

private func flow(
    showing windows: @escaping @Sendable () -> [OnScreenWindow],
    at time: @escaping @Sendable () -> ContinuousClock.Instant,
    ledger: FrameLedger = FrameLedger()
) async -> FrameFlow {
    let flow = FrameFlow(
        maxFramesPerSecond: 1,
        displays: 2,
        exclusions: .defaults,
        ledger: ledger,
        listWindows: windows,
        now: time,
        ownWindows: OwnWindows()
    )
    var plan = CaptureFilterPlan(includedProcessIDs: [10], exceptedWindowIDs: [])
    plan.browserProcessIDs = [10]
    plan.clearedBrowserWindows = [1: "Board"]
    await flow.started(plan: plan, displays: [1, 2])
    _ = flow.arrived(squareFrame(x: 0, at: 0), onDisplayAt: screen)
    _ = flow.arrived(
        squareFrame(x: 0, at: 0, displayID: 2),
        onDisplayAt: CGRect(x: 1_000, y: 0, width: 1_000, height: 700)
    )
    return flow
}

@Test func anExtraScreenshotNeedsEverythingOnTheDisplayToBeAllowed() async {
    let bench = Bench()
    let title = OSAllocatedUnfairLock(initialState: "Board")
    let flow = await flow(
        showing: {
            [
                OnScreenWindow(
                    windowID: 1,
                    processID: 10,
                    title: title.withLock { $0 },
                    frame: CGRect(x: 0, y: 0, width: 400, height: 400)
                )
            ]
        },
        at: { bench.time }
    )
    let checked = bench.time
    bench.pass(.seconds(1))
    func kind(isAway: Bool = false) -> ExtraScreenshots.Kind? {
        flow.extraScreenshot(on: 1, checkedAt: checked, isAway: isAway)
    }
    #expect(kind() == .newFilter)
    #expect(kind(isAway: true) == nil)
    #expect(flow.extraScreenshot(on: 3, checkedAt: checked, isAway: false) == nil)
    title.withLock { $0 = "Something else" }
    #expect(kind() == nil)
    title.withLock { $0 = "Board" }
    #expect(kind() == .newFilter)
    flow.gate.filterChanging()
    #expect(kind() == nil)
}

@Test func aWindowThatOpenedAfterTheCheckMeansNoExtraScreenshot() async {
    let bench = Bench()
    let flow = await flow(showing: { [] }, at: { bench.time })
    flow.windowAppeared(at: bench.time)
    bench.pass(.milliseconds(100))
    let checked = bench.time
    bench.pass(.seconds(1))
    #expect(flow.extraScreenshot(on: 1, checkedAt: checked, isAway: false) == .newFilter)
    flow.windowAppeared(at: bench.time)
    bench.pass(.milliseconds(100))
    #expect(flow.extraScreenshot(on: 1, checkedAt: checked, isAway: false) == nil)
}

@Test func nothingIsAllowedWhileAHiddenWindowSettlesOrAfterRecordingStopped() async {
    let bench = Bench()
    let flow = await flow(showing: { [] }, at: { bench.time })
    var hiding = CaptureFilterPlan(includedProcessIDs: [10], exceptedWindowIDs: [7])
    hiding.browserProcessIDs = [10]
    _ = await flow.surveyed(startedAt: bench.time, plan: hiding, displays: [1]) { _ in true }
    #expect(flow.extraScreenshot(on: 1, checkedAt: bench.time, isAway: false) == nil)
    bench.pass(.seconds(3))
    #expect(flow.extraScreenshot(on: 1, checkedAt: bench.time, isAway: false) == .newFilter)
    await flow.stopped()
    #expect(flow.extraScreenshot(on: 1, checkedAt: bench.time, isAway: false) == nil)
}

@Test func anOpenRecallWindowIsPicturedOnlyWhileItIsApproved() async {
    let bench = Bench()
    let own = OwnWindows(now: { bench.time })
    let token = UUID()
    let window = OnScreenWindow(
        windowID: 9,
        processID: 13,
        title: "Recall Search",
        frame: CGRect(x: 0, y: 0, width: 400, height: 400),
        layer: 3
    )
    let flow = FrameFlow(
        maxFramesPerSecond: 1,
        displays: 1,
        exclusions: .defaults,
        ledger: FrameLedger(),
        listWindows: { [window] },
        now: { bench.time },
        ownWindows: own
    )
    let plan = CaptureFilterPlan.make(
        apps: [
            ScreenApp(processID: 10, bundleID: "com.apple.Notes"),
            ScreenApp(processID: 13, bundleID: OwnApp.bundleID),
        ],
        windows: [
            ScreenWindow(
                windowID: 9,
                processID: 13,
                title: "Recall Search",
                frame: window.frame
            )
        ],
        exclusions: .defaults,
        ownProcessID: 13,
        ownBundleID: OwnApp.bundleID,
        ownWindows: [9: token]
    )
    own.show(9, as: token)
    await flow.started(plan: plan, displays: [1])
    _ = flow.arrived(squareFrame(x: 0, at: 0), onDisplayAt: screen)
    let checked = bench.time
    bench.pass(.seconds(1))
    #expect(flow.extraScreenshot(on: 1, checkedAt: checked, isAway: false) == nil)
    #expect(flow.approvedOwnWindow(in: plan) == nil)
    own.approve(token)
    #expect(flow.extraScreenshot(on: 1, checkedAt: checked, isAway: false) == .ownWindow)
    #expect(flow.approvedOwnWindow(in: plan) == 9)
    own.hold(token)
    #expect(flow.extraScreenshot(on: 1, checkedAt: checked, isAway: false) == nil)
    #expect(flow.approvedOwnWindow(in: plan) == nil)
    own.show(9, as: UUID())
    #expect(flow.approvedOwnWindow(in: plan) == nil)
}

@Test func aChangeThatHidesAllowsNothingOnAnyDisplayAndOneThatAddsDoes() async {
    let bench = Bench()
    let flow = await flow(showing: { [] }, at: { bench.time })
    let found = OSAllocatedUnfairLock(initialState: [ExtraScreenshots.Kind?]())
    @Sendable func look() {
        for display: UInt32 in [1, 2] {
            let kind = flow.extraScreenshot(on: display, checkedAt: bench.time, isAway: false)
            found.withLock { $0.append(kind) }
        }
    }
    var plan = CaptureFilterPlan(includedProcessIDs: [10, 11], exceptedWindowIDs: [])
    plan.browserProcessIDs = [10]
    plan.clearedBrowserWindows = [1: "Board"]
    _ = await flow.surveyed(startedAt: bench.time, plan: plan, displays: [1, 2]) { _ in
        look()
        return true
    }
    #expect(found.withLock { $0 } == [.newFilter, .newFilter, .newFilter, .newFilter])
    found.withLock { $0 = [] }
    plan.exceptedWindowIDs = [7]
    _ = await flow.surveyed(startedAt: bench.time, plan: plan, displays: [1, 2]) { _ in
        look()
        return true
    }
    #expect(found.withLock { $0 } == [nil, nil, nil, nil])
}

@Test func aRecorderTakesNoExtraScreenshotsUnlessItsToldTo() async throws {
    let test = try VisualTestFolder()
    let recorder = FrameRecorder(context: test.context)
    #expect(await recorder.ledger.extras == nil)
}

private func countingLedger(_ bench: Bench) -> FrameLedger {
    FrameLedger(extraScreenshots: bench.count, now: { bench.time }, write: { _ in })
}

private func until(_ isDone: @Sendable () -> Bool) async {
    while !isDone(), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(1)) }
}

@Test(.timeLimit(.minutes(1)))
func withoutACountTheFilterChangesAndNothingExtraIsAsked() async {
    let bench = Bench()
    #expect(FrameLedger().extras == nil)
    let flow = await flow(showing: { [] }, at: { bench.time })
    let updated = await flow.timingExtraScreenshot(
        on: 1,
        checkedAt: bench.time,
        sleep: { _ in Issue.record("waited to ask") },
        isAway: { false },
        ask: { _ in { _ in Issue.record("asked without a count") } },
        update: { true }
    )
    #expect(updated)
}

@Test(.timeLimit(.minutes(1)), arguments: [true, false])
func anUnansweredExtraScreenshotHoldsNothingUp(works: Bool) async throws {
    let bench = Bench()
    let ledger = countingLedger(bench)
    let flow = await flow(showing: { [] }, at: { bench.time }, ledger: ledger)
    let times = ledger.screenshots
    let updated = await flow.timingExtraScreenshot(
        on: 1,
        checkedAt: bench.time,
        sleep: { duration in
            await until { times.isChanging }
            bench.pass(duration)
        },
        isAway: { false },
        ask: { kind in { _ in bench.state.withLock { $0.asked.append(kind) } } },
        update: {
            let change = times.changeStarted()
            await until { !bench.asked.isEmpty }
            times.changeEnded(change)
            return works
        }
    )
    #expect(updated == works)
    #expect(bench.asked == [.newFilter])

    let test = try VisualTestFolder()
    let recorder = FrameRecorder(
        context: test.context,
        source: FakeFrameSource(),
        frontWindow: FakeFrontWindow(),
        segmentDuration: 300,
        now: { moment(1) },
        makeEncoder: nil,
        ledger: ledger
    )
    try await recorder.start()
    await recorder.discardBuffered()
    var state = RecordingState()
    state.paused = true
    await recorder.apply(state)
    await recorder.stop()
}

@Test(.timeLimit(.minutes(1)))
func nothingExtraIsAskedWhileAway() async {
    let bench = Bench()
    let ledger = countingLedger(bench)
    let flow = await flow(showing: { [] }, at: { bench.time }, ledger: ledger)
    let times = ledger.screenshots
    let looked = OSAllocatedUnfairLock(initialState: false)
    _ = await flow.timingExtraScreenshot(
        on: 1,
        checkedAt: bench.time,
        sleep: { _ in await until { times.isChanging } },
        isAway: {
            looked.withLock { $0 = true }
            return true
        },
        ask: { _ in { _ in bench.state.withLock { $0.asked.append(.newFilter) } } },
        update: {
            let change = times.changeStarted()
            await until { looked.withLock { $0 } }
            try? await Task.sleep(for: .milliseconds(20))
            times.changeEnded(change)
            return true
        }
    )
    #expect(bench.asked.isEmpty)
}

@Test(.timeLimit(.minutes(1)))
func theWaitEndsWithTheFilterChange() async {
    let bench = Bench()
    let flow = await flow(
        showing: { [] },
        at: { bench.time },
        ledger: countingLedger(bench)
    )
    let steps = OSAllocatedUnfairLock(initialState: (waiting: false, ended: false))
    _ = await flow.timingExtraScreenshot(
        on: 1,
        checkedAt: bench.time,
        sleep: { _ in
            steps.withLock { $0.waiting = true }
            do {
                try await Task.sleep(for: .seconds(600))
            } catch {
                steps.withLock { $0.ended = true }
                throw error
            }
        },
        isAway: { false },
        ask: { _ in { _ in Issue.record("asked after the change ended") } },
        update: {
            await until { steps.withLock { $0.waiting } }
            return true
        }
    )
    await until { steps.withLock { $0.ended } }
}

@Test(arguments: ["delete", "pause", "stop"])
func theRecorderHoldsExtraScreenshotsBack(after action: String) async throws {
    let test = try VisualTestFolder()
    let bench = Bench()
    let ledger = FrameLedger(
        extraScreenshots: bench.count,
        now: { bench.time },
        write: { _ in }
    )
    let recorder = FrameRecorder(
        context: test.context,
        source: FakeFrameSource(),
        frontWindow: FakeFrontWindow(),
        segmentDuration: 300,
        now: { moment(1) },
        makeEncoder: nil,
        ledger: ledger
    )
    try await recorder.start()
    let extras = try #require(ledger.extras)
    let checked = bench.time
    bench.pass(.seconds(1))
    switch action {
    case "delete": await recorder.discardBuffered()
    case "pause":
        var state = RecordingState()
        state.paused = true
        await recorder.apply(state)
    default: await recorder.stop()
    }
    await bench.change(extras, ledger.screenshots, checkFrom: checked)
    #expect(bench.asked.isEmpty)
    bench.pass(.seconds(1))
    await bench.change(extras, ledger.screenshots)
    #expect(bench.asked.count == 1)
    await recorder.stop()
}
