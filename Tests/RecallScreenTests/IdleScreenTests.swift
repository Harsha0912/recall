import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallScreen

@Test func anHourOfAnUnchangedScreenKeepsOneFrameAndWritesNoFile() async throws {
    let test = try VisualTestFolder()
    let frames = FrameRecorder(
        context: test.context,
        source: FakeFrameSource(),
        frontWindow: FakeFrontWindow(),
        segmentDuration: 300,
        now: { moment(3_601) }
    )

    let buffer = PixelBuffers.make(width: 32, height: 20) { context in
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 4, y: 4, width: 10, height: 10))
    }
    let still = ScreenFrame(pixelBuffer: try #require(buffer), capturedAt: moment(0), displayID: 1)
    for second in 0...3_600 {
        await frames.handle(
            ScreenFrame(
                pixelBuffer: still.pixelBuffer,
                capturedAt: moment(Double(second)),
                displayID: still.displayID
            )
        )
    }

    let counts = await frames.frameCounts()
    #expect(counts.seen == 3_601)
    #expect(counts.kept == 1)
    #expect(counts.skippedUnchanged == 3_600)
    #expect(counts.segmentsSaved == 0)
    #expect(test.allFiles().allSatisfy { $0.hasPrefix("recall.db") })
    #expect(try test.context.database.video.frameCount() == 0)
}
