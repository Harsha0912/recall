import Testing

@testable import RecallScreen

@Test func anUntouchedMacAsksForAFrameEveryFiveSecondsAtMost() {
    #expect(DisplayStream.frameInterval(maxFramesPerSecond: 1, resting: false) == 1)
    #expect(DisplayStream.frameInterval(maxFramesPerSecond: 0.5, resting: false) == 2)
    #expect(DisplayStream.frameInterval(maxFramesPerSecond: 1, resting: true) == 5)
    #expect(DisplayStream.frameInterval(maxFramesPerSecond: 0.1, resting: true) == 10)
}

@Test func anUntouchedMacSurveysOnlyForHeldFramesOrOnceAMinute() {
    let due = ScreenCaptureFrameSource.surveyDue(resting:heldFrames:sinceLast:)

    #expect(due(false, 0, .seconds(2)))
    #expect(!due(true, 0, .seconds(2)))
    #expect(due(true, 1, .seconds(2)))
    #expect(!due(true, 0, .seconds(8)))
    #expect(due(true, 0, .seconds(60)))
}
