import CoreVideo
import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallScreen

private actor FinishStop {
    private var isOpen = false
    private var isReached = false
    private var watching: [CheckedContinuation<Void, Never>] = []
    private var held: [CheckedContinuation<Void, Never>] = []

    func pass() async {
        isReached = true
        for watcher in watching { watcher.resume() }
        watching = []
        if !isOpen { await withCheckedContinuation { held.append($0) } }
    }

    func reached() async -> Bool {
        if !isReached, !isOpen { await withCheckedContinuation { watching.append($0) } }
        return isReached
    }

    func open() {
        isOpen = true
        for waiting in watching + held { waiting.resume() }
        watching = []
        held = []
    }
}

private final class StoppingEncoder: VideoSegmentEncoder, @unchecked Sendable {
    let width: Int
    let height: Int
    private let stop: FinishStop

    init(width: Int, height: Int, stop: FinishStop) {
        self.width = width
        self.height = height
        self.stop = stop
    }

    func append(_ pixelBuffer: CVPixelBuffer, at offset: TimeInterval) async throws -> Bool {
        true
    }

    func finish(at offset: TimeInterval) async throws -> Data {
        await stop.pass()
        return Data("not a real movie".utf8)
    }

    func cancel() {}
}

private final class SetClock: @unchecked Sendable {
    private let lock = NSLock()
    private var seconds: TimeInterval

    init(_ seconds: TimeInterval) {
        self.seconds = seconds
    }

    var now: Date { lock.withLock { moment(seconds) } }

    func set(_ value: TimeInterval) {
        lock.withLock { seconds = value }
    }
}

private func recorder(
    _ test: VisualTestFolder,
    clock: SetClock,
    stop: FinishStop
) -> FrameRecorder {
    FrameRecorder(
        context: test.context,
        source: FakeFrameSource(),
        frontWindow: FakeFrontWindow(),
        segmentDuration: 300,
        now: { clock.now },
        makeEncoder: { StoppingEncoder(width: $0, height: $1, stop: stop) },
        earlySaveTiming: EarlySaveTiming(holdChecks: [], wait: { _ in })
    )
}

@Test func aDeleteWhileAnEarlySaveClosesOneDisplayDropsTheOtherToo() async throws {
    let test = try VisualTestFolder()
    defer { try? FileManager.default.removeItem(at: test.folder) }
    let stop = FinishStop()
    let frames = recorder(test, clock: SetClock(100), stop: stop)
    try await frames.start()
    await frames.handle(squareFrame(x: 0, at: 1, displayID: 1))
    await frames.handle(squareFrame(x: 100, at: 1, displayID: 2))
    try #require(await frames.frameCounts().kept == 2)

    let asked = [moment(0)...moment(50)]
    let save = try #require(await frames.saveBuffered(capturedIn: asked))
    let ending = Task {
        await save.value
        await stop.open()
    }
    try #require(await stop.reached())
    await frames.discardBuffered()
    await stop.open()
    await ending.value
    await frames.stop()

    #expect(try test.context.database.video.frameCount() == 0)
    #expect(test.allFiles().filter { $0.hasSuffix(".mp4.enc") }.isEmpty)
}

@Test func aTimelineGetsItsPicturesAtOnceAfterTheClockIsSetBack() async throws {
    let test = try VisualTestFolder()
    defer { try? FileManager.default.removeItem(at: test.folder) }
    let clock = SetClock(60)
    let stop = FinishStop()
    await stop.open()
    let frames = recorder(test, clock: clock, stop: stop)
    try await frames.start()
    await frames.handle(squareFrame(x: 0, at: 0))
    let before = [moment(-1)...moment(60)]
    let first = try #require(await frames.saveBuffered(capturedIn: before))
    await first.value
    try #require(await frames.frameCounts().segmentsSaved == 1)

    clock.set(30)
    await frames.handle(squareFrame(x: 150, at: 25))
    let after = [moment(-1)...moment(30)]
    let second = await frames.saveBuffered(capturedIn: after)
    await second?.value

    #expect(await frames.frameCounts().segmentsSaved == 2)
    await frames.stop()
}
