import Foundation
import Testing
import os

@testable import RecallScreen

private final class Watch: Sendable {
    private let time = OSAllocatedUnfairLock(initialState: SuspendingClock.now)
    private let written = OSAllocatedUnfairLock(initialState: [String]())

    var lines: [String] { written.withLock { $0 } }

    func pass(_ duration: Duration) { time.withLock { $0 += duration } }

    func times() -> ScreenshotTimes {
        ScreenshotTimes(
            now: { self.time.withLock { $0 } },
            write: { line in self.written.withLock { $0.append(line) } }
        )
    }

    func take(_ times: ScreenshotTimes, in duration: Duration, worked: Bool = true) {
        let request = times.asked()
        pass(duration)
        times.answered(request, worked: worked)
    }
}

@Test func screenshotTimesAreSortedByWhetherAFilterChangeWasRunning() {
    let watch = Watch()
    let times = watch.times()
    watch.take(times, in: .milliseconds(30))
    let change = times.changeStarted()
    watch.take(times, in: .milliseconds(400))
    watch.take(times, in: .milliseconds(100))
    times.changeEnded(change)
    watch.pass(.seconds(1))
    watch.take(times, in: .milliseconds(60))
    watch.pass(.seconds(120))
    watch.take(times, in: .milliseconds(50))
    #expect(
        watch.lines == [
            "screenshot times: during a filter change 2 answered, middle 400 ms, "
                + "slowest tenth from 400 ms, longest 400 ms, 1 over 150 ms; "
                + "just after one 1 answered, middle 60 ms, slowest tenth from 60 ms, "
                + "longest 60 ms, 0 over 150 ms; "
                + "with none running 2 answered, middle 50 ms, slowest tenth from 50 ms, "
                + "longest 50 ms, 0 over 150 ms"
        ]
    )
}

@Test func aScreenshotCountsForTheMomentItWasAskedFor() {
    let watch = Watch()
    let times = watch.times()
    let change = times.changeStarted()
    let request = times.asked()
    watch.pass(.seconds(4))
    times.changeEnded(change)
    times.answered(request, worked: true)
    #expect(request.change == .running)
    #expect(times.asked().change == .recent)
    watch.pass(ScreenshotTimes.recently)
    #expect(times.asked().change == .none)
}

@Test func twoDisplaysChangingAtOnceCountUntilBothAreDone() {
    let watch = Watch()
    let times = watch.times()
    let first = times.changeStarted()
    let second = times.changeStarted()
    times.changeEnded(first)
    times.changeEnded(first)
    #expect(times.asked().change == .running)
    times.changeEnded(second)
    #expect(times.asked().change == .recent)
}

@Test func aChangeMacOSNeverFinishesStopsCountingAfterTwentySeconds() {
    let watch = Watch()
    let times = watch.times()
    let stuck = times.changeStarted()
    watch.pass(.seconds(19))
    #expect(times.asked().change == .running)
    watch.pass(.seconds(1))
    #expect(times.asked().change == .none)
    times.changeEnded(stuck)
    #expect(times.asked().change == .none)
}

@Test func aLineIsWrittenEveryTwoMinutesAndOnlyWithNewNumbers() {
    let watch = Watch()
    let times = watch.times()
    for _ in 0..<119 {
        watch.take(times, in: .milliseconds(20))
        watch.pass(.milliseconds(980))
    }
    #expect(watch.lines.isEmpty)
    watch.pass(.seconds(1))
    watch.take(times, in: .milliseconds(20))
    #expect(watch.lines.count == 1)
    #expect(watch.lines.first?.contains("with none running 120 answered") == true)
    watch.pass(.seconds(600))
    #expect(watch.lines.count == 1)
    watch.take(times, in: .milliseconds(20))
    #expect(watch.lines.count == 2)
    #expect(watch.lines.last?.contains("with none running 1 answered") == true)
}

@Test func failedAndMissingAnswersAreCountedApart() {
    let watch = Watch()
    let times = watch.times()
    _ = times.changeStarted()
    let lost = times.asked()
    watch.take(times, in: .milliseconds(10), worked: false)
    watch.pass(.seconds(120))
    _ = times.changeStarted()
    watch.take(times, in: .milliseconds(10))
    #expect(
        watch.lines == [
            "screenshot times: during a filter change 1 answered, middle 10 ms, "
                + "slowest tenth from 10 ms, longest 10 ms, 0 over 150 ms, "
                + "1 failed, 1 still waiting"
        ]
    )
    times.answered(lost, worked: true)
    times.answered(lost, worked: true)
    watch.pass(.seconds(120))
    _ = times.changeStarted()
    watch.take(times, in: .milliseconds(10))
    #expect(watch.lines.last?.contains("during a filter change 2 answered") == true)
}
