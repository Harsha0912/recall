import Foundation
import RecallCore
import RecallProcessTestSupport
import RecallStorage
import Testing

@testable import RecallScreen

private final class AwayFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var away = false

    var value: Bool {
        get { lock.withLock { away } }
        set { lock.withLock { away = newValue } }
    }
}

private func recorder(_ test: VisualTestFolder, away: AwayFlag) -> FrameRecorder {
    FrameRecorder(
        context: test.context,
        source: FakeFrameSource(),
        frontWindow: FakeFrontWindow(),
        segmentDuration: 300,
        now: { moment(100) },
        makeEncoder: makeHEVCEncoder,
        isAway: { away.value }
    )
}

@Test func aFrameThatArrivesAfterTheScreenLocksIsDropped() async throws {
    let test = try VisualTestFolder()
    let away = AwayFlag()
    let frames = recorder(test, away: away)

    away.value = true
    await frames.handle(squareFrame(x: 0, at: 0))
    await frames.handle(CheckedFrame(frame: squareFrame(x: 100, at: 2), capturedWhileAway: true))
    away.value = false
    await frames.handle(squareFrame(x: 200, at: 4))

    let counts = await frames.frameCounts()
    #expect(counts.droppedWhileAway == 2)
    #expect(counts.kept == 1)
    #expect(await frames.ledger.snapshot.drops[.away] == 2)
}

@Test func aClockThatJumpsBackStartsANewSegmentAndKeepsRecording() async throws {
    let test = try VisualTestFolder()
    let frames = recorder(test, away: AwayFlag())

    await frames.handle(squareFrame(x: 0, at: 3_600))
    await frames.handle(squareFrame(x: 150, at: 10))
    try await waitUntil { await frames.frameCounts().segmentsSaved == 1 }

    let counts = await frames.frameCounts()
    #expect(counts.kept == 2)
    #expect(counts.segmentsSaved == 1)
}

@Test func theFrameKeeperKeepsAFrameStampedBeforeTheLastAfterTheClockGoesBack() throws {
    var keeper = FrameKeeper(maxFramesPerSecond: 1)
    let first = try #require(LumaThumbnail(pixelBuffer: squareFrame(x: 0, at: 0).pixelBuffer))
    let second = try #require(LumaThumbnail(pixelBuffer: squareFrame(x: 150, at: 0).pixelBuffer))
    keeper.markKept(first, displayID: 1, at: moment(3_600))

    #expect(keeper.shouldKeep(second, displayID: 1, at: moment(10)))
    #expect(!keeper.shouldKeep(second, displayID: 1, at: moment(3_600.5)))
}
