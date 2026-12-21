import CoreVideo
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
    #expect(FrameInbox.maxWaitingBytes >= HeldFrames.maxBytes)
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

@Test func aLargeFrameDisplacesOnlyTheOldestFramesNeededToFit() async throws {
    let ledger = FrameLedger(write: { _ in })
    let small = squareFrame(x: 0, at: 0)
    let big = try #require(PixelBuffers.make(width: 640, height: 384))
    let smallBytes = CVPixelBufferGetDataSize(small.pixelBuffer)
    let bigBytes = CVPixelBufferGetDataSize(big)
    try #require(bigBytes >= smallBytes * 2 && smallBytes > 0)
    let inbox = FrameInbox(capacity: 8, maxBytes: bigBytes + smallBytes, ledger: ledger)
    inbox.put(CheckedFrame(frame: small))
    for second in 1...2 {
        inbox.put(CheckedFrame(frame: squareFrame(x: second, at: Double(second))))
    }
    #expect(inbox.dropped == 0)
    inbox.put(
        CheckedFrame(frame: ScreenFrame(pixelBuffer: big, capturedAt: moment(3), displayID: 2))
    )
    inbox.finish()
    var kept: [ScreenFrame] = []
    for await frame in inbox.frames {
        kept.append(frame.frame)
    }
    #expect(kept.map(\.capturedAt) == [moment(2), moment(3)])
    #expect(kept.map(\.displayID) == [1, 2])
    #expect(inbox.dropped == 2)
    #expect(ledger.snapshot.drops == [.savingBehind: 2])
}

@Test func anOversizedFrameCanStillBeTheOnlyWaitingFrame() async {
    let first = squareFrame(x: 0, at: 0)
    let inbox = FrameInbox(capacity: 4, maxBytes: CVPixelBufferGetDataSize(first.pixelBuffer) - 1)
    inbox.put(CheckedFrame(frame: first))
    inbox.put(CheckedFrame(frame: squareFrame(x: 1, at: 1)))
    inbox.finish()
    var kept: [Date] = []
    for await frame in inbox.frames {
        kept.append(frame.frame.capturedAt)
    }
    #expect(kept == [moment(1)])
    #expect(inbox.dropped == 1)
}

@Test func takingAFrameRestoresRoomAndFinishingDrainsOnlyAcceptedFrames() async {
    let first = squareFrame(x: 0, at: 0)
    let inbox = FrameInbox(capacity: 4, maxBytes: CVPixelBufferGetDataSize(first.pixelBuffer) * 2)
    var frames = inbox.frames.makeAsyncIterator()
    inbox.put(CheckedFrame(frame: first))
    let taken = await frames.next()
    #expect(taken?.frame.capturedAt == moment(0))
    inbox.put(CheckedFrame(frame: squareFrame(x: 1, at: 1)))
    inbox.put(CheckedFrame(frame: squareFrame(x: 2, at: 2)))
    inbox.finish()
    inbox.put(CheckedFrame(frame: squareFrame(x: 3, at: 3)))
    inbox.finish()
    var kept: [Date] = []
    while let frame = await frames.next() {
        kept.append(frame.frame.capturedAt)
    }
    #expect(kept == [moment(1), moment(2)])
    #expect(inbox.dropped == 0)
}

@Test func aFrameHandedToAWaitingReaderSurvivesTheNextBurst() async throws {
    let ledger = FrameLedger(write: { _ in })
    let inbox = FrameInbox(capacity: 4, maxBytes: 1, ledger: ledger)
    let (gate, resume) = AsyncStream.makeStream(of: Void.self)
    let consumer = Task {
        var kept: [Date] = []
        for await frame in inbox.frames {
            kept.append(frame.frame.capturedAt)
            if kept.count == 1 {
                for await _ in gate {}
            }
        }
        return kept
    }
    defer {
        inbox.finish()
        resume.finish()
    }
    try await waitUntil(within: 5) { inbox.hasWaitingReader }
    try #require(inbox.hasWaitingReader)
    for second in 0..<3 {
        inbox.put(CheckedFrame(frame: squareFrame(x: second, at: Double(second))))
    }
    inbox.finish()
    resume.finish()
    #expect(await consumer.value == [moment(0), moment(2)])
    #expect(inbox.dropped == 1)
    #expect(ledger.snapshot.drops == [.savingBehind: 1])
}

@Test(arguments: [false, true])
func anIdleFrameReaderStopsOnFinishOrCancellation(cancel: Bool) async throws {
    let inbox = FrameInbox(capacity: 1)
    let consumer = Task {
        var reader = inbox.frames.makeAsyncIterator()
        return await reader.next()
    }
    defer { inbox.finish() }
    try await waitUntil(within: 5) { inbox.hasWaitingReader }
    try #require(inbox.hasWaitingReader)
    if cancel {
        consumer.cancel()
    } else {
        inbox.finish()
    }
    #expect(!inbox.hasWaitingReader)
    inbox.put(CheckedFrame(frame: squareFrame(x: 1, at: 1)))
    inbox.finish()
    #expect(await consumer.value == nil)
    #expect(inbox.dropped == 0)
}
