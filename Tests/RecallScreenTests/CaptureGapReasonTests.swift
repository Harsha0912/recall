import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallScreen

private final class GapClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = moment(100)

    var now: Date { lock.withLock { time } }

    func set(_ seconds: TimeInterval) { lock.withLock { time = moment(seconds) } }
}

private func gapRecorder(
    _ test: VisualTestFolder,
    clock: GapClock = GapClock(),
    coverage: CaptureCoverage? = nil
) -> FrameRecorder {
    FrameRecorder(
        context: test.context,
        source: FakeFrameSource(),
        frontWindow: FakeFrontWindow(),
        segmentDuration: 300,
        now: { clock.now },
        makeEncoder: makeHEVCEncoder,
        liveCoverage: coverage
    )
}

private func trial(_ on: Bool = true) -> RecordingState {
    var state = RecordingState()
    if on { state.visualTrial = VisualTrial(steadySampling: true) }
    return state
}

private func kept(_ seconds: TimeInterval, x: Int) -> CheckedFrame {
    CheckedFrame(frame: squareFrame(x: x, at: seconds))
}

private func blocked(_ seconds: TimeInterval, _ reason: ExclusionReason) -> CheckedFrame {
    CheckedFrame(frame: squareFrame(x: 200, at: seconds), blockedBy: reason)
}

private func spans(_ test: VisualTestFolder, display: UInt32 = 1) throws -> [CoverageSpan] {
    try CoverageReader(database: test.context.database, files: test.context.mediaFiles)
        .coverage(from: moment(0), to: moment(10), displayID: display)
}

private func blockedSpans(_ spans: [CoverageSpan]) -> [CoverageSpan] {
    spans.filter {
        if case .blocked = $0.answer { return true }
        return false
    }
}

@Test func aBlockedFrameInsideASavedSegmentLeavesOnlyACoarsePoint() async throws {
    let test = try VisualTestFolder()
    let recorder = gapRecorder(test)
    await recorder.apply(trial())
    try await recorder.start()
    await recorder.handle(kept(0, x: 0))
    await recorder.handle(blocked(1, .blockedApp(bundleID: "org.example.bank")))
    await recorder.handle(blocked(2, .browserURLUnavailable))
    await recorder.handle(kept(3, x: 90))
    await recorder.stop()

    let points = blockedSpans(try spans(test))
    #expect(points.map(\.start) == [moment(1), moment(2)])
    #expect(points.map(\.answer) == [.blocked(.blockedApp), .blocked(.addressUnavailable)])
    #expect(points.allSatisfy { $0.end <= $0.start.addingTimeInterval(0.001) })
    let rows = try test.context.database.video.frames(from: .distantPast, to: .distantFuture)
    #expect(rows.map(\.capturedAt) == [moment(0), moment(3)])
}

@Test func noPointIsKeptWithoutATrialBeforeASegmentOrWhileAway() async throws {
    let plain = try VisualTestFolder()
    let off = gapRecorder(plain)
    await off.apply(trial(false))
    try await off.start()
    await off.handle(kept(0, x: 0))
    await off.handle(blocked(1, .privateWindow))
    await off.handle(kept(3, x: 90))
    await off.stop()
    #expect(blockedSpans(try spans(plain)).isEmpty)

    let test = try VisualTestFolder()
    let recorder = gapRecorder(test)
    await recorder.apply(trial())
    try await recorder.start()
    await recorder.handle(blocked(0, .privateWindow))
    await recorder.handle(kept(1, x: 0))
    var away = blocked(2, .privateWindow)
    away.capturedWhileAway = true
    await recorder.handle(away)
    await recorder.handle(kept(3, x: 90))
    await recorder.stop()

    let read = try spans(test)
    #expect(blockedSpans(read).isEmpty)
    let fresh = read.filter {
        if case .kept = $0.answer { return true }
        return false
    }
    #expect(fresh.map(\.start) == [moment(1), moment(3)])
}

@Test func aDiscardTakesTheBlockedPointsWithItsSegment() async throws {
    let test = try VisualTestFolder()
    let recorder = gapRecorder(test)
    await recorder.apply(trial())
    try await recorder.start()
    await recorder.handle(kept(0, x: 0))
    await recorder.handle(blocked(1, .blockedHost("example.org")))
    await recorder.discardBuffered()
    await recorder.stop()

    let read = try spans(test)
    #expect(read.allSatisfy { $0.answer == .unknown(.noRecord) })
}

@Test func aPauseDiscardTakesTheBlockedPointsOfItsOpenSegment() async throws {
    let test = try VisualTestFolder()
    let recorder = gapRecorder(test)
    await recorder.apply(trial())
    try await recorder.start()
    await recorder.handle(kept(0, x: 0))
    await recorder.handle(blocked(1, .privateWindow))
    var paused = trial()
    paused.paused = true
    await recorder.apply(paused)
    await recorder.stop()

    #expect(try spans(test).allSatisfy { $0.answer == .unknown(.noRecord) })
    #expect(try test.context.database.video.frames(from: .distantPast, to: .distantFuture).isEmpty)
}

@Test func evidenceKeepsEveryKeptFrameAndClipsBlockedPointsToTheSegment() {
    let frames = [10.0, 11].map {
        SegmentEvidence.Kept(
            frame: KeptFrame(capturedAt: moment($0), offsetMilliseconds: Int(($0 - 10) * 1_000))
        )
    }
    let marks = [9.0, 10, 10.5, 11.0005, 12, 13].map {
        SegmentEvidence.Blocked(at: moment($0), reason: .privateWindow)
    }
    let evidence = SegmentEvidence.kept(
        session: CaptureSessionID(),
        frames: frames,
        blocked: marks,
        endingAt: moment(12)
    )

    #expect(evidence.slots.map(\.start) == [10, 10.5, 11, 11.0005].map(moment))
    #expect(
        evidence.slots.map(\.state) == [
            .fresh(offsetMilliseconds: 0, source: .stream),
            .blocked(.privateWindow),
            .fresh(offsetMilliseconds: 1_000, source: .stream),
            .blocked(.privateWindow),
        ]
    )
    #expect(evidence.slots[2].end == moment(11.0005))
    #expect(evidence.slots.allSatisfy { $0.start < $0.end && $0.end <= moment(12) })
    #expect(
        evidence.slots.allSatisfy {
            $0.restriction == .shareable && $0.affectedWindows.isEmpty && $0.apps == nil
        }
    )
    #expect(evidence.attribution == .windowListings)
}

private func span(
    _ from: Double,
    _ to: Double,
    _ answer: CoverageAnswer,
    display: UInt32 = 1
) -> CoverageSpan {
    CoverageSpan(start: moment(from), end: moment(to), displayID: display, answer: answer)
}

private let gap = CoverageAnswer.unknown(.noRecord)

@Test func theLastAttemptIsReportedOnlyWithProofOnTheSameDisplay() {
    let point = [
        span(8.5, 9.5, gap), span(9.5, 9.501, .blocked(.blockedApp)), span(9.501, 10.6, gap),
    ]
    let attempt = CaptureExplanation.lastAttempt(at: moment(10.5), displayID: 1, in: point, hold: 2)
    #expect(attempt == CaptureAttempt(at: moment(9.5), reason: .blockedApp))

    #expect(
        CaptureExplanation.lastAttempt(
            at: moment(10.5),
            displayID: 1,
            in: [span(8.5, 10.6, gap)],
            hold: 2
        ) == nil
    )
    #expect(
        CaptureExplanation.lastAttempt(at: moment(9.5), displayID: 1, in: point, hold: 2) == nil
    )
    let otherDisplay = [
        span(8.5, 10.6, gap),
        span(9.5, 9.501, .blocked(.blockedApp), display: 2),
    ]
    #expect(
        CaptureExplanation.lastAttempt(at: moment(10.5), displayID: 1, in: otherDisplay, hold: 2)
            == nil
    )
    #expect(
        CaptureExplanation.lastAttempt(at: moment(10.5), displayID: 2, in: otherDisplay, hold: 2)
            == nil
    )
}

@Test func aLaterOrUnclearRecordEndsTheLastAttempt() {
    let blockedThen = [span(8.6, 9, gap), span(9, 9.001, .blocked(.privateWindow))]
    for later in [
        CoverageAnswer.pending,
        .unknown(.deleted),
        .unknown(.hidden),
        .unknown(.unreadable),
        .unknown(.mismatch),
        .missing(.other),
    ] {
        let spans =
            blockedThen + [span(9.001, 9.5, gap), span(9.5, 9.6, later), span(9.6, 10.6, gap)]
        #expect(
            CaptureExplanation.lastAttempt(at: moment(10.5), displayID: 1, in: spans, hold: 2)
                == nil,
            "\(later)"
        )
    }
    for stopped in [BlockReason.paused, .away] {
        let spans = [span(8.6, 9, gap), span(9, 9.5, .blocked(stopped)), span(9.5, 10.6, gap)]
        #expect(
            CaptureExplanation.lastAttempt(at: moment(10.5), displayID: 1, in: spans, hold: 2)
                == nil
        )
    }
    let old = [span(5, 5.001, .blocked(.privateWindow)), span(5.001, 10.6, gap)]
    #expect(CaptureExplanation.lastAttempt(at: moment(10.5), displayID: 1, in: old, hold: 2) == nil)
}

@Test func pauseAndAwaySpansAreExplainedOnlyInMemoryWhileTheTrialIsOn() async throws {
    let test = try VisualTestFolder()
    let clock = GapClock()
    let coverage = CaptureCoverage()
    let recorder = gapRecorder(test, clock: clock, coverage: coverage)
    clock.set(10)
    await recorder.apply(trial())
    try await recorder.start()
    var paused = trial()
    paused.paused = true
    clock.set(20)
    await recorder.apply(paused)
    clock.set(30)
    await recorder.apply(trial())
    var away = trial()
    away.screenAway = true
    clock.set(40)
    await recorder.apply(away)
    clock.set(50)
    await recorder.apply(trial())

    #expect(coverage.explanation(at: moment(19)) == nil)
    #expect(coverage.explanation(at: moment(25)) == .paused)
    #expect(coverage.explanation(at: moment(30)) == nil)
    #expect(coverage.explanation(at: moment(45)) == .away)
    #expect(coverage.explanation(at: moment(55)) == nil)
    await recorder.discardBuffered()
    #expect(coverage.explanation(at: moment(25)) == nil)
    #expect(coverage.explanation(at: moment(45)) == nil)
    clock.set(60)
    await recorder.apply(paused)
    #expect(coverage.explanation(at: moment(65)) == .paused)
    await recorder.stop()
    #expect(coverage.explanation(at: moment(65)) == nil)

    let plain = try VisualTestFolder()
    let quiet = CaptureCoverage()
    let off = gapRecorder(plain, clock: clock, coverage: quiet)
    await off.apply(trial(false))
    try await off.start()
    var offPaused = trial(false)
    offPaused.paused = true
    clock.set(60)
    await off.apply(offPaused)
    #expect(quiet.explanation(at: moment(65)) == nil)
    await off.stop()
}

@Test func theInMemoryStopsAreBoundedAndForgotten() {
    let coverage = CaptureCoverage()
    for index in 0..<70 {
        coverage.stopped(.paused, at: moment(Double(index * 10)))
        coverage.stopped(nil, at: moment(Double(index * 10 + 5)))
    }
    #expect(coverage.explanation(at: moment(2)) == nil)
    #expect(coverage.explanation(at: moment(62)) == .paused)
    #expect(coverage.explanation(at: moment(692)) == .paused)
    #expect(coverage.explanation(at: moment(697)) == nil)

    coverage.stopped(.away, at: moment(100_000))
    #expect(coverage.explanation(at: moment(692)) == nil)
    #expect(coverage.explanation(at: moment(100_001)) == .away)
    coverage.forgetStops(from: moment(99_999))
    #expect(coverage.explanation(at: moment(100_001)) == nil)
}
