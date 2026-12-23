import Foundation
import RecallCore
import Testing
import os

@testable import RecallScreen
@testable import RecallStorage

private struct LateDelete {
    let test: VisualTestFolder
    let frames: FrameRecorder
    let request: OSAllocatedUnfairLock<Date?>

    init(earlier: Date? = nil) throws {
        let request = OSAllocatedUnfairLock(initialState: earlier)
        let gate = EncoderGate()
        gate.open()
        self.request = request
        test = try VisualTestFolder()
        frames = FrameRecorder(
            context: test.context,
            source: FakeFrameSource(),
            frontWindow: FakeFrontWindow(),
            segmentDuration: 300,
            now: { moment(100) },
            makeEncoder: { width, height in
                HoldingEncoder(width: width, height: height, gate: gate)
            },
            savedControl: {
                RecordingState(discardBuffersRequestedAt: request.withLock { $0 })
            }
        )
    }

    func ask(at seconds: TimeInterval) { request.withLock { $0 = moment(seconds) } }

    func deleteAll() throws {
        _ = try test.context.database.deleteRecords(from: .distantPast, to: .distantFuture)
    }

    func savedPictures() throws -> Int { try test.context.database.video.frameCount() }

    func files() -> Int {
        MediaSweep.files(under: MediaFolder(dataDirectory: test.context.dataDirectory).root).count
    }
}

@Test func videoThatEndsBeforeTheAppHearsADeleteIsNotSaved() async throws {
    let late = try LateDelete()
    await late.frames.handle(squareFrame(x: 0, at: 1))
    late.ask(at: 2)
    try late.deleteAll()
    await late.frames.saveOpenSegments(endingAt: moment(3))
    #expect(try late.savedPictures() == 0)
    #expect(late.files() == 0)

    await late.frames.discardBuffered()
    await late.frames.handle(squareFrame(x: 40, at: 4))
    await late.frames.saveOpenSegments(endingAt: moment(5))
    #expect(try late.savedPictures() == 1)
}

@Test func aDeleteAskedForDuringAVideoSaveTakesTheVideoBack() async throws {
    let late = try LateDelete()
    await late.frames.handle(squareFrame(x: 0, at: 1))
    let gate = DispatchSemaphore(value: 0)
    let queue = await late.frames.saveQueue
    queue.async { gate.wait() }
    let saving = Task { await late.frames.saveOpenSegments(endingAt: moment(2)) }
    try await waitUntil { await late.frames.saving != nil }
    late.ask(at: 2)
    try late.deleteAll()
    gate.signal()
    await saving.value

    #expect(try late.savedPictures() == 0)
    #expect(late.files() == 0)
    #expect(await late.frames.frameCounts().savesLeftAfterDelete == 0)
}

@Test func videoFromAfterADeleteIsKeptThoughTheAppHasNotHeardIt() async throws {
    let late = try LateDelete()
    late.ask(at: 2)
    await late.frames.handle(squareFrame(x: 0, at: 8))
    await late.frames.saveOpenSegments(endingAt: moment(9))
    #expect(try late.savedPictures() == 1)
}

@Test func aDeleteFromBeforeTheRecorderStartedCostsNoVideo() async throws {
    let late = try LateDelete(earlier: moment(1))
    await late.frames.handle(squareFrame(x: 0, at: 2))
    await late.frames.saveOpenSegments(endingAt: moment(3))
    #expect(try late.savedPictures() == 1)
}
