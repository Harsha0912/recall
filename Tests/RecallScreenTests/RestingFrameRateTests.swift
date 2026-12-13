import Testing

@testable import RecallScreen

@Test func anUntouchedMacAsksForAFrameEveryFiveSecondsAtMost() {
    #expect(DisplayStream.frameInterval(maxFramesPerSecond: 1, resting: false) == 1)
    #expect(DisplayStream.frameInterval(maxFramesPerSecond: 0.5, resting: false) == 2)
    #expect(DisplayStream.frameInterval(maxFramesPerSecond: 1, resting: true) == 5)
    #expect(DisplayStream.frameInterval(maxFramesPerSecond: 0.1, resting: true) == 10)
}
