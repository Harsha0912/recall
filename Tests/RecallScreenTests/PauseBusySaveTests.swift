import Foundation
import RecallCore
import RecallProcessTestSupport
import Testing
import os

@testable import RecallScreen
@testable import RecallStorage

private final class RetryGate: @unchecked Sendable {
    private let lock = NSLock()
    private let release = DispatchSemaphore(value: 0)
    private var holding = false
    private var held = 0

    var isHolding: Bool { lock.withLock { holding } }
    var holds: Int { lock.withLock { held } }

    func hold() {
        lock.withLock {
            holding = true
            held += 1
        }
        _ = release.wait(timeout: .now() + .seconds(longestWait))
    }

    func open() { release.signal() }
}

private struct BusyPauseRig {
    let test: VisualTestFolder
    let writer: RecallDatabase
    let context: CaptureContext
    let recorder: FrameRecorder
    let gate = RetryGate()
    let space = OSAllocatedUnfairLock(initialState: VideoSpace.resume)
    let state: RecordingState

    init(steady: Bool) throws {
        test = try VisualTestFolder()
        let keys = InMemoryKeyStore()
        let url = test.folder.appendingPathComponent("busy.db")
        let database = try RecallDatabase(databaseURL: url, keyStore: keys)
        writer = try RecallDatabase(databaseURL: url, keyStore: keys)
        database.database.setBusyTimeout(milliseconds: 0)
        var state = RecordingState()
        if steady { state.visualTrial = VisualTrial(steadySampling: true) }
        self.state = state
        let gate = gate
        let space = space
        context = CaptureContext(
            config: test.context.config,
            hardware: .heavy,
            database: database,
            mediaFiles: test.context.mediaFiles
        )
        recorder = FrameRecorder(
            context: context,
            source: FakeFrameSource(),
            frontWindow: FakeFrontWindow(),
            segmentDuration: 300,
            now: { moment(12) },
            makeEncoder: nil,
            busyRetry: BusyRetry(attempts: 2) { gate.hold() },
            videoSpace: VideoSpace(interval: .seconds(120)) { _ in space.withLock { $0 } }
        )
    }

    var discarded: DiscardedVideo { DiscardedVideo(dataDirectory: test.folder) }

    var folder: MediaFolder { MediaFolder(dataDirectory: test.folder) }

    func mediaFiles() -> [String] { MediaSweep.files(under: folder.root) }

    @discardableResult
    func keepOlderPendingMovie() throws -> VideoSegment {
        let files = try test.context.mediaFiles.store()
        let path = try files.write(
            Data("older movie".utf8),
            kind: .video,
            startedAt: moment(-600),
            fileExtension: "mp4"
        )
        let row = VideoSegment(
            displayID: 1,
            file: path,
            startedAt: moment(-600),
            endedAt: moment(-590),
            bytes: try files.folder.url(for: path).fileSize(),
            width: 64,
            height: 36
        )
        let frame = PendingFrame(capturedAt: moment(-600), offsetMilliseconds: 0)
        try PendingMediaRows.keep(.video(row, frames: [frame]), in: files)
        return row
    }

    func stopForLowSpaceWhileBusy() async throws -> Task<Void, Never> {
        await recorder.apply(state)
        try await recorder.start()
        await recorder.handle(squareFrame(x: 0, at: 1))
        try #require(await recorder.frameCounts().kept == 1)
        try writer.database.execute("BEGIN IMMEDIATE")
        space.withLock { $0 = VideoSpace.stop - 1 }
        let stopping = Task { await recorder.checkVideoSpace() }
        try await waitUntil { gate.isHolding }
        try #require(gate.isHolding)
        return stopping
    }

    func fillAMovieWhileBusy() async throws {
        await recorder.apply(state)
        try await recorder.start()
        await recorder.handle(squareFrame(x: 0, at: 1))
        try writer.database.execute("BEGIN IMMEDIATE")
        await recorder.handle(squareFrame(x: 100, at: 400))
        try await waitUntil { gate.holds == 1 }
        try #require(gate.holds == 1)
        try #require(await recorder.frameCounts().kept == 2)
    }

    func pause() async throws -> Task<Void, Never> {
        var paused = state
        paused.paused = true
        let pause = Task { [paused] in await recorder.apply(paused) }
        try await waitUntil { await recorder.statusLine() == "paused" }
        return pause
    }

    func recoveredFrames() throws -> [Date] {
        let sweep = MediaSweep(
            database: writer,
            mediaFolder: folder,
            playbackFolder: test.folder.appendingPathComponent("playback"),
            mediaFiles: test.context.mediaFiles
        )
        _ = try sweep.run(now: Date().addingTimeInterval(3_600))
        return try writer.video.frames(from: .distantPast, to: .distantFuture).map(\.capturedAt)
    }
}

@Suite struct PauseBusySaveTests {
    @Test(arguments: [false, true])
    func aPauseDiscardsAMovieWhoseSaveStaysBusy(steady: Bool) async throws {
        let rig = try BusyPauseRig(steady: steady)
        defer { try? FileManager.default.removeItem(at: rig.test.folder) }
        defer { rig.gate.open() }
        try rig.keepOlderPendingMovie()
        let older = Set(rig.mediaFiles())
        let stopping = try await rig.stopForLowSpaceWhileBusy()
        let pause = try await rig.pause()
        rig.gate.open()
        await stopping.value
        await pause.value

        #expect(Set(rig.mediaFiles()) == older)
        #expect(await rig.recorder.frameCounts().savesLeftAfterDelete == 0)
        #expect(await rig.recorder.problemLine()?.contains("could not") != true)
        try rig.writer.database.execute("COMMIT")
        #expect(try rig.recoveredFrames() == [moment(-600)])
        await rig.recorder.stop()
    }

    @Test(arguments: [false, true])
    func aBusyPauseKeepsAFinishedMoviePutOffAndDiscardsTheOpenOne(steady: Bool) async throws {
        let rig = try BusyPauseRig(steady: steady)
        defer { try? FileManager.default.removeItem(at: rig.test.folder) }
        defer { rig.gate.open() }
        try await rig.fillAMovieWhileBusy()
        rig.gate.open()
        await rig.recorder.savesFinished()
        #expect(PendingMediaRows.count(in: rig.folder) == 1)

        rig.space.withLock { $0 = VideoSpace.stop - 1 }
        let stopping = Task { await rig.recorder.checkVideoSpace() }
        try await waitUntil { rig.gate.holds == 2 }
        try #require(rig.gate.holds == 2)
        let pause = try await rig.pause()
        rig.gate.open()
        await stopping.value
        await pause.value

        #expect(await rig.recorder.frameCounts().savesLeftAfterDelete == 0)
        try rig.writer.database.execute("COMMIT")
        #expect(try rig.recoveredFrames() == [moment(1)])
        #expect(try rig.discarded.files().isEmpty)
        await rig.recorder.stop()
    }

    @Test func aBusyPauseKeepsAFinishedMovieBeingSavedAndDiscardsTheOpenOne() async throws {
        let rig = try BusyPauseRig(steady: false)
        defer { try? FileManager.default.removeItem(at: rig.test.folder) }
        defer { rig.gate.open() }
        try await rig.fillAMovieWhileBusy()
        rig.space.withLock { $0 = VideoSpace.stop - 1 }
        let stopping = Task { await rig.recorder.checkVideoSpace() }
        try await waitUntil {
            guard await rig.recorder.videoGap.hold != nil else { return false }
            return await rig.recorder.openSegments.isEmpty
        }
        #expect(await rig.recorder.openSegments.isEmpty)
        let pause = try await rig.pause()
        rig.gate.open()
        await stopping.value
        await pause.value

        #expect(await rig.recorder.frameCounts().savesLeftAfterDelete == 0)
        try rig.writer.database.execute("COMMIT")
        #expect(try rig.recoveredFrames() == [moment(1)])
        #expect(try rig.discarded.files().isEmpty)
        await rig.recorder.stop()
    }

    @Test(arguments: [false, true])
    func aBusySaveWithNoPauseIsRecovered(steady: Bool) async throws {
        let rig = try BusyPauseRig(steady: steady)
        defer { try? FileManager.default.removeItem(at: rig.test.folder) }
        defer { rig.gate.open() }
        let stopping = try await rig.stopForLowSpaceWhileBusy()
        rig.gate.open()
        await stopping.value

        #expect(PendingMediaRows.count(in: rig.folder) == 1)
        try rig.writer.database.execute("COMMIT")
        #expect(try rig.recoveredFrames() == [moment(1)])
        await rig.recorder.stop()
    }

    @Test(arguments: [false, true])
    func anOrdinaryPauseKeepsAFinishedMovieWhoseSaveStaysBusy(steady: Bool) async throws {
        let rig = try BusyPauseRig(steady: steady)
        defer { try? FileManager.default.removeItem(at: rig.test.folder) }
        defer { rig.gate.open() }
        await rig.recorder.apply(rig.state)
        try await rig.recorder.start()
        await rig.recorder.handle(squareFrame(x: 0, at: 1))
        try rig.writer.database.execute("BEGIN IMMEDIATE")
        await rig.recorder.handle(squareFrame(x: 100, at: 400))
        try await waitUntil { rig.gate.isHolding }
        try #require(rig.gate.isHolding)
        let pause = try await rig.pause()
        rig.gate.open()
        await pause.value
        await rig.recorder.savesFinished()

        try rig.writer.database.execute("COMMIT")
        #expect(try rig.recoveredFrames() == [moment(1)])
        await rig.recorder.stop()
    }

    @Test(arguments: [false, true])
    func aDeleteDuringABusySaveLeavesNothingToRecover(steady: Bool) async throws {
        let rig = try BusyPauseRig(steady: steady)
        defer { try? FileManager.default.removeItem(at: rig.test.folder) }
        defer { rig.gate.open() }
        let stopping = try await rig.stopForLowSpaceWhileBusy()
        let delete = Task { await rig.recorder.discardBuffered() }
        try await waitUntil { await rig.recorder.bufferDiscards == 1 }
        rig.gate.open()
        await stopping.value
        await delete.value

        #expect(rig.mediaFiles().isEmpty)
        try rig.writer.database.execute("COMMIT")
        #expect(try rig.recoveredFrames().isEmpty)
        await rig.recorder.stop()
    }

    @Test func aMovieRecoveredBeforeItsDiscardIsStillRemoved() throws {
        let rig = try BusyPauseRig(steady: false)
        defer { try? FileManager.default.removeItem(at: rig.test.folder) }
        let segment = try rig.keepOlderPendingMovie()
        #expect(try rig.recoveredFrames() == [moment(-600)])

        try rig.discarded.remove(segment.file, from: rig.context.database)

        #expect(try rig.recoveredFrames().isEmpty)
        #expect(rig.mediaFiles().isEmpty)
    }

    @Test func aRecoveredRowThatStaysLockedIsHiddenUntilItGoes() throws {
        let rig = try BusyPauseRig(steady: false)
        defer { try? FileManager.default.removeItem(at: rig.test.folder) }
        let segment = try rig.keepOlderPendingMovie()
        #expect(try rig.recoveredFrames() == [moment(-600)])
        try rig.writer.database.execute("BEGIN IMMEDIATE")

        #expect(throws: StorageError.self) {
            try rig.discarded.remove(segment.file, from: rig.context.database)
        }
        #expect(rig.mediaFiles().isEmpty)
        #expect(try rig.discarded.files() == [segment.file])
        #expect(try rig.context.database.video.frame(nearest: moment(-600)) == nil)
        try rig.writer.database.execute("COMMIT")
        #expect(try rig.recoveredFrames().isEmpty)
        #expect(try rig.discarded.files().isEmpty)
    }

    @Test func aPauseReportsADeferredMovieItCannotRemove() async throws {
        let rig = try BusyPauseRig(steady: false)
        defer { try? FileManager.default.removeItem(at: rig.test.folder) }
        defer { rig.gate.open() }
        let stopping = try await rig.stopForLowSpaceWhileBusy()
        let movie = try #require(rig.mediaFiles().first)
        let url = rig.folder.root.appendingPathComponent(movie)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: url.path)
        defer {
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: url.path)
        }
        let pause = try await rig.pause()
        rig.gate.open()
        await stopping.value
        await pause.value

        let status = await rig.recorder.statusLine()
        #expect(status == "paused, 1 discarded video is still being removed")
        #expect(PendingMediaRows.count(in: rig.folder) == 0)
        try rig.writer.database.execute("COMMIT")
        #expect(try rig.recoveredFrames().isEmpty)
        await rig.recorder.stop()
    }
}
