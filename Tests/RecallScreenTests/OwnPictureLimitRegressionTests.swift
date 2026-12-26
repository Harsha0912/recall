import Foundation
import RecallCore
import Testing

@testable import RecallScreen

@Test func waitingPicturesOfRecallNeverPileUp() {
    let ledger = FrameLedger()
    let flow = FrameFlow(
        maxFramesPerSecond: 10,
        displays: 1,
        exclusions: .defaults,
        ledger: ledger,
        listWindows: { [] },
        ownWindows: OwnWindows()
    )
    let start = ContinuousClock.now
    let token = UUID()
    for second in 1...20 {
        var frame = squareFrame(x: 0, at: TimeInterval(second))
        frame.heldAt = start + .seconds(second)
        frame.ownWindow = token
        flow.pictured(frame)
    }
    #expect(flow.ownPictures.count == 16)
    #expect(ledger.snapshot.drops == [.holdFull: 4])
    let kept = flow.ownPictures.take(upTo: start + .seconds(20))
    #expect(kept.map(\.capturedAt) == (5...20).map { moment(TimeInterval($0)) })
}
