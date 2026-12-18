import CoreMedia
import CoreVideo
import Foundation
import RecallCore
import ScreenCaptureKit
import Testing

@testable import RecallScreen

private let origin = ContinuousClock.now

private func at(_ seconds: Double) -> ContinuousClock.Instant {
    origin + .microseconds(Int((seconds * 1_000_000).rounded()))
}

private func seconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
}

private func stillThumbnail() throws -> LumaThumbnail {
    try #require(LumaThumbnail(pixelBuffer: squareFrame(x: 0, at: 0).pixelBuffer))
}

private func steadyKeeper() -> FrameKeeper {
    var keeper = FrameKeeper(maxFramesPerSecond: 0.5)
    keeper.reset(steady: true)
    return keeper
}

private struct Simulation {
    let still: LumaThumbnail
    var cadence = SteadyCadence(startedAt: at(0))
    var keeper = steadyKeeper()
    var fresh: [Double] = []
    var kept: [Double] = []

    var keptGaps: [Double] { zip(kept.dropFirst(), kept).map { $0 - $1 } }

    mutating func run(
        until end: Double,
        stream: [Double] = [],
        latency: (Int) -> Double = { _ in 0.03 }
    ) {
        var pending = stream.sorted()[...]
        var fills = 0
        while true {
            let dueAt = cadence.due
            let due = seconds(dueAt - origin)
            if let next = pending.first, next <= due, next < end {
                pending.removeFirst()
                cadence.streamReported(.fresh, at: at(next))
                deliver(next)
                continue
            }
            guard due < end else { return }
            guard let token = cadence.tick(at: dueAt, displayAsleep: false) else { continue }
            let arrived = dueAt + .microseconds(Int(latency(fills) * 1_000_000))
            fills += 1
            if cadence.snapshotFinished(token, at: arrived, failure: nil) {
                deliver(due)
            }
        }
    }

    private mutating func deliver(_ time: Double) {
        fresh.append(time)
        guard keeper.shouldKeep(still, displayID: 1, at: moment(time)) else { return }
        keeper.markKept(still, displayID: 1, at: moment(time))
        kept.append(time)
    }
}

private func changingScreen(from start: Double, to end: Double) -> [Double] {
    Array(stride(from: start, to: end, by: 61.0 / 60.0))
}

@Test func aStillDisplayGetsOneFreshCaptureEverySecondAndNeverTwo() throws {
    var run = Simulation(still: try stillThumbnail())
    run.run(until: 1_800, stream: [0.05])
    let report = run.cadence.report(at: at(1_800))

    #expect(report.slots == 1_800)
    #expect(report.fresh == 1_800)
    #expect(report.stream == 1)
    #expect(report.snapshots == 1_799)
    #expect(run.kept == run.fresh)
    #expect(run.keptGaps.allSatisfy { $0 >= 0.99 && $0 < 1.2 })
    #expect(seconds(report.longestGap) < 1.2)
}

@Test func aChangingScreenNeedsNoFills() throws {
    var run = Simulation(still: try stillThumbnail())
    run.run(until: 1_800, stream: changingScreen(from: 0.02, to: 1_800))
    let report = run.cadence.report(at: at(1_800))

    #expect(report.snapshots == 0)
    #expect(report.stream == run.fresh.count)
    #expect(run.kept == run.fresh)
    #expect(seconds(report.longestGap) < 1.1)
}

@Test func fillsTakeOverWithinASecondWhenMotionStopsAndYieldWhenItReturns() throws {
    var run = Simulation(still: try stillThumbnail())
    let stream = changingScreen(from: 0.02, to: 30) + changingScreen(from: 90.5, to: 120)
    run.run(until: 150, stream: stream)
    let report = run.cadence.report(at: at(150))

    #expect(report.snapshots == 93)
    #expect(report.extra == 4)
    #expect(run.kept.count == 149)
    #expect(run.keptGaps.allSatisfy { $0 >= 0.9 && $0 < 1.2 })
    #expect(seconds(report.longestGap) < 1.2)
}

@Test func aPointerTwitchRightAfterAFillDoesNotCostTheNextSecond() throws {
    var run = Simulation(still: try stillThumbnail())
    run.run(until: 10, stream: [0.05, 2.7])
    let report = run.cadence.report(at: at(10))

    #expect(report.extra == 1)
    #expect(run.kept == [0.05, 1.2, 2.2, 3.2, 4.2, 5.2, 6.2, 7.2, 8.2, 9.2])
}

@Test func fillLatencyNeverMovesAFillOutOfItsSecond() throws {
    var run = Simulation(still: try stillThumbnail())
    run.run(until: 60, stream: [0.05]) { $0.isMultiple(of: 2) ? 0.14 : 0.01 }
    let report = run.cadence.report(at: at(60))

    #expect(report.snapshots == 59)
    #expect(report.failed.isEmpty)
    #expect(run.kept.count == 60)
    #expect(run.keptGaps.dropFirst().allSatisfy { abs($0 - 1) < 0.000_01 })
}

@Test func anIdleReportIsCountedButIsNeverAFreshCapture() {
    var cadence = SteadyCadence(startedAt: at(0))
    for tenth in 1...9 { cadence.streamReported(.idle, at: at(Double(tenth) / 10)) }

    let token = cadence.tick(at: at(1), displayAsleep: false)
    #expect(token != nil)
    let before = cadence.report(at: at(1))
    #expect(before.idle == 9)
    #expect(before.fresh == 0)
    #expect(seconds(before.longestGap) == 1)
}

@Test func aStuckFillWaitsTwoSecondsThenIsAbandonedAndArrivesTooLateToCount() throws {
    var cadence = SteadyCadence(startedAt: at(0))
    let firstRequest = cadence.tick(at: at(1), displayAsleep: false)
    let first = try #require(firstRequest)

    let whileStuck = cadence.tick(at: at(2), displayAsleep: false)
    #expect(whileStuck == nil)
    let secondRequest = cadence.tick(at: at(3), displayAsleep: false)
    let second = try #require(secondRequest)
    let nextArrival = cadence.snapshotFinished(second, at: at(3.05), failure: nil)
    #expect(nextArrival)
    let lateArrival = cadence.snapshotFinished(first, at: at(3.5), failure: nil)
    #expect(!lateArrival)

    let report = cadence.report(at: at(3.05))
    #expect(report.skipped[.pending] == 1)
    #expect(report.failed[.lost] == 1)
    #expect(report.snapshots == 1)
    #expect(seconds(report.longestGap) == 3)
}

@Test func lostFillsAreAbandonedAtMostThreeAtATime() {
    var cadence = SteadyCadence(startedAt: at(0))
    var requests: [Int] = []
    for second in 1...20 {
        if let token = cadence.tick(at: at(Double(second)), displayAsleep: false) {
            requests.append(token)
        }
    }
    #expect(requests.count == 4)
    #expect(cadence.report(at: at(20)).failed[.lost] == 3)

    let stale = cadence.snapshotFinished(requests[0], at: at(20.5), failure: nil)
    #expect(!stale)
    let afterOneReturns = cadence.tick(at: at(21), displayAsleep: false)
    #expect(afterOneReturns != nil)
}

@Test func lostFillsProbeAgainMoreSlowlyAndNeverExceedEightOutstanding() {
    var cadence = SteadyCadence(startedAt: at(0))
    var requested: [Int] = []
    for second in 1...4_000 {
        if cadence.tick(at: at(Double(second)), displayAsleep: false) != nil {
            requested.append(second)
        }
    }

    #expect(requested == [1, 3, 5, 7, 67, 187, 427, 907, 1_867])
    #expect(cadence.report(at: at(4_000)).failed[.lost] == 8)
}

@Test func anArrivingLostFillFreesItsPlace() throws {
    var cadence = SteadyCadence(startedAt: at(0))
    var tokens: [Int] = []
    for second in 1...10 {
        if let token = cadence.tick(at: at(Double(second)), displayAsleep: false) {
            tokens.append(token)
        }
    }
    let late = cadence.snapshotFinished(try #require(tokens.first), at: at(10.5), failure: nil)
    #expect(!late)

    let next = cadence.tick(at: at(11), displayAsleep: false)
    #expect(next != nil)
}

@Test func aLateFillPushesTheNextOneBackInsteadOfCrowdingIt() throws {
    var cadence = SteadyCadence(startedAt: at(0))
    let lateRequest = cadence.tick(at: at(1.15), displayAsleep: false)
    let late = try #require(lateRequest)
    let lateArrival = cadence.snapshotFinished(late, at: at(1.17), failure: nil)
    #expect(lateArrival)

    let crowded = cadence.tick(at: at(2), displayAsleep: false)
    #expect(crowded == nil)
    #expect(cadence.due == at(2.075))
    let nextRequest = cadence.tick(at: at(2.075), displayAsleep: false)
    #expect(nextRequest != nil)
    #expect(cadence.report(at: at(2.075)).skipped.isEmpty)
}

@Test func aSlowFillIsDroppedEvenWhenItArrives() throws {
    var cadence = SteadyCadence(startedAt: at(0))
    let request = cadence.tick(at: at(1), displayAsleep: false)
    let token = try #require(request)
    let slow = cadence.snapshotFinished(token, at: at(1.2), failure: nil)

    #expect(!slow)
    #expect(cadence.report(at: at(1.2)).failed == [.slow: 1])
}

@Test func aFillOverlappingAFilterChangeOrBeatenByAStreamFrameIsNotFresh() throws {
    var cadence = SteadyCadence(startedAt: at(0))
    let firstRequest = cadence.tick(at: at(1), displayAsleep: false, filter: 4)
    let first = try #require(firstRequest)
    let changed = cadence.snapshotFinished(first, at: at(1.05), filter: 6, failure: nil)
    #expect(!changed)

    let secondRequest = cadence.tick(at: at(2), displayAsleep: false, filter: 6)
    let second = try #require(secondRequest)
    cadence.streamReported(.fresh, at: at(2.02))
    let beaten = cadence.snapshotFinished(second, at: at(2.05), filter: 6, failure: nil)
    #expect(!beaten)

    let report = cadence.report(at: at(2.05))
    #expect(report.failed == [.filterChanged: 1])
    #expect(report.extra == 1)
    #expect(report.stream == 1)
    #expect(report.snapshots == 0)
}

@Test func asleepBlankSuspendedAndStoppedDisplaysAreSkippedNotFilled() throws {
    var cadence = SteadyCadence(startedAt: at(0))
    let whileAsleep = cadence.tick(at: at(1), displayAsleep: true)
    #expect(whileAsleep == nil)
    for (second, status) in [
        (2.0, SteadyCadence.StreamStatus.blank), (3, .suspended), (4, .stopped),
    ] {
        cadence.streamReported(status, at: at(second - 0.5))
        let skipped = cadence.tick(at: at(second), displayAsleep: false)
        #expect(skipped == nil)
    }
    let tokenRequest = cadence.tick(at: at(5), displayAsleep: false)
    let token = try #require(tokenRequest)
    let resumed = cadence.snapshotFinished(token, at: at(5.02), failure: nil)
    #expect(resumed)

    let report = cadence.report(at: at(5.02))
    #expect(report.skipped == [.asleep: 1, .blank: 1, .suspended: 1, .stopped: 1])
    #expect(report.snapshots == 1)
}

@Test func aFailedOrStaleSnapshotIsNeverFresh() throws {
    var cadence = SteadyCadence(startedAt: at(0))
    var second = 1.0
    for failure in [SteadyCounts.Failure.error, .format] {
        let tokenRequest = cadence.tick(at: at(second), displayAsleep: false)
        let token = try #require(tokenRequest)
        let failed = cadence.snapshotFinished(token, at: at(second + 0.01), failure: failure)
        #expect(!failed)
        let stale = cadence.snapshotFinished(token, at: at(second + 0.02), failure: nil)
        #expect(!stale)
        second += 1
    }

    let report = cadence.report(at: at(second))
    #expect(report.fresh == 0)
    #expect(report.failed == [.error: 1, .format: 1])
}

@Test func aSnapshotWithoutPicturesOrInAnotherFormatIsRejected() throws {
    let good = try #require(PixelBuffers.make(width: 64, height: 64))
    var wrong: CVPixelBuffer?
    CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &wrong)
    let frame = { (buffer: CVPixelBuffer) in
        ScreenFrame(pixelBuffer: buffer, capturedAt: moment(0), displayID: 1, origin: .snapshot)
    }

    #expect(DisplayStream.snapshotFailure(nil) == .error)
    #expect(DisplayStream.snapshotFailure(frame(try #require(wrong))) == .format)
    #expect(DisplayStream.snapshotFailure(frame(good)) == nil)
}

@Test func onlySteadySamplingShowsThePointerAndIgnoresRest() {
    let plain = FrameSourceSettings(
        resolutionScale: 1,
        maxFramesPerSecond: 1,
        exclusions: .defaults
    )
    var steady = plain
    steady.trial = VisualTrial(steadySampling: true, keepUnreadAddressLocally: true)

    let off = DisplayStream.configuration(width: 1_001, height: 600, settings: plain)
    let on = DisplayStream.configuration(width: 1_001, height: 600, settings: steady)
    #expect(!off.showsCursor)
    #expect(on.showsCursor)
    #expect(on.minimumFrameInterval.seconds == 1)
    #expect(on.width == 1_000)
    #expect(DisplayStream.frameInterval(maxFramesPerSecond: 1, resting: true) == 5)
    #expect(DisplayStream.frameInterval(maxFramesPerSecond: 1, resting: true, steady: true) == 1)
}

@Test func theSteadyKeeperKeepsStillFramesOncePerSecondAndNeverTwice() throws {
    let still = try #require(LumaThumbnail(pixelBuffer: squareFrame(x: 0, at: 0).pixelBuffer))
    var steady = steadyKeeper()
    var plain = FrameKeeper(maxFramesPerSecond: 0.5)

    var kept: [Double] = []
    for half in 0..<120 {
        let time = moment(Double(half) / 2)
        if steady.shouldKeep(still, displayID: 1, at: time) {
            steady.markKept(still, displayID: 1, at: time)
            kept.append(Double(half) / 2)
        }
        if plain.shouldKeep(still, displayID: 1, at: time) {
            plain.markKept(still, displayID: 1, at: time)
        }
    }
    #expect(kept == (0..<60).map(Double.init))
    #expect(plain.lastKeptAt(displayID: 1) == moment(0))
    #expect(steady.shouldKeep(still, displayID: 1, at: moment(59.95)))
    #expect(!steady.shouldKeep(still, displayID: 1, at: moment(59.85)))
}

@Test func steadyCountsAddAcrossDisplays() {
    var first = SteadyCounts()
    first.slots = 10
    first.snapshots = 9
    first.skipped = [.asleep: 1]
    first.longestGap = .seconds(2)
    var second = SteadyCounts()
    second.slots = 10
    second.stream = 10
    second.failed = [.slow: 1]
    second.longestGap = .milliseconds(1_100)

    first.add(second)
    #expect(first.slots == 20)
    #expect(first.fresh == 19)
    #expect(first.longestGap == .seconds(2))
    #expect(
        first.line
            == "steady 1/s: 20 slots, 19 fresh (10 stream, 9 filled), 0 extra stream frames, "
            + "0 idle reports, "
            + "skipped 1 asleep, failed 1 slow, longest gap 2.0 s"
    )
}
