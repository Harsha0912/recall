import Foundation
import Testing

@testable import RecallScreen

@Test func aWallClockStepBackDoesNotReleaseAFrameCapturedAfterTheSurveyStarted() {
    let held = HeldFrames(maxFramesPerSecond: 1)
    let surveyStarted = ContinuousClock.now
    var frame = squareFrame(x: 10, at: 0)
    frame.capturedAt = Date().addingTimeInterval(-3_600)
    frame.heldAt = surveyStarted + .milliseconds(500)
    held.add(frame)
    #expect(held.surveyFinished(startedAt: surveyStarted, appliedAt: nil, tightened: false).isEmpty)
    let released = held.surveyFinished(
        startedAt: surveyStarted + .seconds(1),
        appliedAt: nil,
        tightened: false
    )
    #expect(released.map(\.capturedAt) == [frame.capturedAt])
}

@Test func aWallClockStepBackDoesNotKeepAFrameThatATighterFilterMustDrop() {
    let held = HeldFrames(maxFramesPerSecond: 1)
    let applied = ContinuousClock.now
    var frame = squareFrame(x: 10, at: 0)
    frame.capturedAt = Date().addingTimeInterval(3_600)
    frame.heldAt = applied - .seconds(1)
    held.add(frame)
    #expect(held.surveyFinished(startedAt: applied, appliedAt: applied, tightened: true).isEmpty)
    #expect(held.dropped == 1)
}
