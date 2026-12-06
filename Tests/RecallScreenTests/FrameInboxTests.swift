import Foundation
import Testing

@testable import RecallScreen

@Test func theFrameBufferHoldsEverythingTheHoldCanReleaseAtOnce() {
    for (rate, displays) in [(1.0, 1), (1.0, 3), (2.0, 2), (0.5, 4)] {
        let capacity = FrameInbox.capacity(maxFramesPerSecond: rate, displays: displays)
        #expect(capacity >= HeldFrames.capacity(maxFramesPerSecond: rate, displays: displays))
        #expect(capacity >= FrameInbox.fewestFrames)
    }
    #expect(FrameInbox.capacity(maxFramesPerSecond: 1, displays: 3) == 33)
}

@Test func aReleasedBatchLargerThanTheBufferCountsWhatItDropped() async {
    let inbox = FrameInbox(capacity: 4)
    for second in 0..<7 {
        inbox.put(CheckedFrame(frame: squareFrame(x: second, at: Double(second))))
    }
    inbox.finish()
    #expect(inbox.dropped == 3)
    var kept: [Date] = []
    for await frame in inbox.frames {
        kept.append(frame.frame.capturedAt)
    }
    #expect(kept == (3..<7).map { moment(Double($0)) })
}
