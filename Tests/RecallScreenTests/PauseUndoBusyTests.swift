import Foundation
import RecallCore
import Testing
import os

@testable import RecallScreen
@testable import RecallStorage

private final class ClockGate: @unchecked Sendable {
    private let lock = NSLock()
    private let release = DispatchSemaphore(value: 0)
    private var armed = false
    private var holding = false

    var isHolding: Bool { lock.withLock { holding } }

    func arm() { lock.withLock { armed = true } }

    func now() -> Date {
        let hold = lock.withLock { () -> Bool in
            defer { armed = false }
            if armed { holding = true }
            return armed
        }
        if hold { _ = release.wait(timeout: .now() + 60) }
        return moment(12)
    }

    func open() { release.signal() }
}

private final class SaveHold: @unchecked Sendable {
    private let lock = NSLock()
    private let release = DispatchSemaphore(value: 0)
    private var holding = false

    var isHolding: Bool { lock.withLock { holding } }

    func hold() {
        lock.withLock { holding = true }
        _ = release.wait(timeout: .now() + 60)
    }

    func open() { release.signal() }
}

extension FrameRecorder {
    fileprivate func finishQueuedSaves() { saveQueue.sync {} }
}

enum DiscardedKind: CaseIterable, Sendable {
    case adaptive, steady, localOnly
}

private struct UndoRig {
    let test: VisualTestFolder
    let context: CaptureContext
    let writer: RecallDatabase
    let recorder: FrameRecorder
    let clock = ClockGate()
    let save = SaveHold()
    let space = OSAllocatedUnfairLock(initialState: VideoSpace.resume)
    let state: RecordingState
    let kind: DiscardedKind

    init(_ kind: DiscardedKind) throws {
        self.kind = kind
        test = try VisualTestFolder()
        let keys = InMemoryKeyStore()
        let url = test.folder.appendingPathComponent("busy.db")
        let database = try RecallDatabase(databaseURL: url, keyStore: keys)
        writer = try RecallDatabase(databaseURL: url, keyStore: keys)
        database.database.setBusyTimeout(milliseconds: 0)
        writer.database.setBusyTimeout(milliseconds: 0)
        var state = RecordingState()
        if kind != .adaptive {
            state.visualTrial = VisualTrial(
                steadySampling: true,
                keepUnreadAddressLocally: kind == .localOnly
            )
        }
        self.state = state
        context = CaptureContext(
            config: test.context.config,
            hardware: .heavy,
            database: database,
            mediaFiles: test.context.mediaFiles
        )
        let (clock, save, space) = (clock, save, space)
        recorder = FrameRecorder(
            context: context,
            source: FakeFrameSource(),
            frontWindow: FakeFrontWindow(),
            segmentDuration: 300,
            now: { clock.now() },
            makeEncoder: nil,
            busyRetry: BusyRetry(attempts: 2) { save.hold() },
            videoSpace: VideoSpace(interval: .seconds(120)) { _ in space.withLock { $0 } },
            removalInterval: .milliseconds(100)
        )
    }

    func files() -> [String] {
        test.allFiles().filter { $0.hasSuffix(".enc") || $0.hasSuffix(".row") }
    }

    func rows() throws -> Int { try writer.mediaFilePaths().count }

    func pauseWhileTheUndoIsLockedOut() async throws {
        await recorder.apply(state)
        try await recorder.start()
        var frame = squareFrame(x: 0, at: 1)
        if kind == .localOnly { frame.visibility = .localOnly(windowIDs: [1]) }
        await recorder.handle(frame)
        try #require(await recorder.frameCounts().kept == 1)
        try writer.database.execute("BEGIN IMMEDIATE")
        space.withLock { $0 = VideoSpace.stop - 1 }
        let stopping = Task { await recorder.checkVideoSpace() }
        try await waitUntil { save.isHolding }
        try #require(save.isHolding)
        clock.arm()
        var paused = state
        paused.paused = true
        let pause = Task { [paused] in await recorder.apply(paused) }
        try await waitUntil { clock.isHolding }
        try #require(clock.isHolding)
        try writer.database.execute("COMMIT")
        save.open()
        try await waitUntil { (try? rows()) == 1 }
        try await waitUntil { (try? writer.database.execute("BEGIN IMMEDIATE")) != nil }
        clock.open()
        await stopping.value
        await pause.value
    }

    var discarded: DiscardedVideo { DiscardedVideo(dataDirectory: test.folder) }

    func sweep() throws -> MediaSweepReport {
        try MediaSweep(
            database: writer,
            mediaFolder: MediaFolder(dataDirectory: test.folder),
            playbackFolder: test.folder.appendingPathComponent("playback"),
            mediaFiles: test.context.mediaFiles
        ).run()
    }

    func save(displayID: UInt32) throws -> VideoSegment {
        let segment = ClosedSegment(
            displayID: displayID,
            startedAt: moment(1),
            endedAt: moment(12),
            width: 64,
            height: 36,
            movie: Data("a movie".utf8),
            frames: [KeptFrame(capturedAt: moment(1), offsetMilliseconds: 0)]
        )
        return try SegmentSaver(database: writer, mediaFiles: test.context.mediaFiles)
            .save(segment)
    }

    func cleanUp() {
        clock.open()
        save.open()
        try? FileManager.default.removeItem(at: test.folder)
    }
}

@Suite struct PauseUndoBusyTests {
    @Test(arguments: DiscardedKind.allCases)
    func aPauseRemovesASavedMovieWhileTheDatabaseStaysBusy(kind: DiscardedKind) async throws {
        let rig = try UndoRig(kind)
        defer { rig.cleanUp() }
        try await rig.pauseWhileTheUndoIsLockedOut()

        #expect(rig.files().isEmpty)
        #expect(try rig.rows() == 1)
        let status = await rig.recorder.statusLine()
        #expect(status == "paused, 1 discarded video is still being removed")
        let video = rig.context.database.video
        #expect(try video.segments(from: .distantPast, to: .distantFuture).isEmpty)
        #expect(try video.frames(from: .distantPast, to: .distantFuture).isEmpty)
        let reader = CoverageReader(database: rig.context.database, files: rig.context.mediaFiles)
        #expect(try reader.localOnlyFrames(from: .distantPast, to: .distantFuture).isEmpty)

        try rig.writer.database.execute("COMMIT")
        try await waitUntil { await rig.recorder.statusLine() == "paused" }
        #expect(try rig.rows() == 0)
        #expect(try rig.writer.video.frameCount() == 0)
        #expect(try rig.discarded.files().isEmpty)
        await rig.recorder.stop()
    }

    @Test(arguments: DiscardedKind.allCases)
    func theNextStartFinishesARemovalTheLastRunCouldNot(kind: DiscardedKind) async throws {
        let rig = try UndoRig(kind)
        defer { rig.cleanUp() }
        try await rig.pauseWhileTheUndoIsLockedOut()
        await rig.recorder.stop()
        await rig.recorder.finishQueuedSaves()
        try rig.writer.database.execute("COMMIT")
        #expect(try rig.rows() == 1)
        let next = FrameRecorder(
            context: rig.context,
            source: FakeFrameSource(),
            frontWindow: FakeFrontWindow(),
            segmentDuration: 300,
            now: { moment(500) },
            makeEncoder: nil,
            removalInterval: .milliseconds(100)
        )
        #expect(await next.statusLine().hasSuffix("1 discarded video is still being removed"))
        try await next.start()
        try await waitUntil { (try? rig.rows()) == 0 }
        #expect(try rig.rows() == 0)
        try await waitUntil { await next.discardsLeft == 0 }
        await next.stop()
    }

    @Test func aSweepFinishesARemovalCutShortBeforeOrAfterTheMovieGoes() throws {
        for removedFirst in [false, true] {
            let rig = try UndoRig(.adaptive)
            defer { rig.cleanUp() }
            let gone = try rig.save(displayID: 1)
            let kept = try rig.save(displayID: 2)
            try rig.writer.database.execute("BEGIN IMMEDIATE")
            #expect(throws: StorageError.self) {
                try rig.discarded.remove(gone.file, from: rig.context.database)
            }
            try rig.writer.database.execute("COMMIT")
            if !removedFirst {
                let files = try rig.test.context.mediaFiles.store()
                try files.write(Data("a movie".utf8), at: gone.file)
            }

            #expect(try rig.writer.video.segment(id: #require(gone.id)) == nil)
            #expect(try rig.writer.video.frame(nearest: moment(1))?.displayID == 2)
            #expect(try rig.sweep().removed == 1)
            #expect(try rig.writer.mediaFilePaths() == [kept.file])
            #expect(rig.files() == [kept.file])
            #expect(try rig.discarded.files().isEmpty)
            #expect(try rig.sweep() == MediaSweepReport())
        }
    }

    @Test func aMarkedPendingRowIsNeverRecovered() throws {
        let rig = try UndoRig(.adaptive)
        defer { rig.cleanUp() }
        let gone = try rig.save(displayID: 1)
        try rig.writer.database.execute("BEGIN IMMEDIATE")
        #expect(throws: StorageError.self) {
            try rig.discarded.remove(gone.file, from: rig.context.database)
        }
        let files = try rig.test.context.mediaFiles.store()
        try files.write(Data("a movie".utf8), at: gone.file)
        var row = gone
        row.id = nil
        let frame = PendingFrame(capturedAt: moment(1), offsetMilliseconds: 0)
        try PendingMediaRows.keep(.video(row, frames: [frame]), in: files)
        try rig.writer.database.execute("COMMIT")

        let report = try rig.sweep()
        #expect(report.recovered == 0)
        #expect(report.lost == 0)
        #expect(try rig.rows() == 0)
        #expect(rig.files().isEmpty)
    }

    @Test func aMovieStillGoesWhenItsMarkerCannotBeWritten() throws {
        let rig = try UndoRig(.adaptive)
        defer { rig.cleanUp() }
        let blocker = rig.test.folder.appendingPathComponent(DiscardedVideo.folderName)
        try Data().write(to: blocker)
        let gone = try rig.save(displayID: 1)
        let kept = try rig.save(displayID: 2)
        try rig.discarded.remove(gone.file, from: rig.context.database)
        #expect(try rig.writer.mediaFilePaths() == [kept.file])
        #expect(rig.files() == [kept.file])
        #expect(try rig.writer.video.segment(id: #require(kept.id)) == kept)
    }

    @Test func aRemovalThatCannotBeMarkedOrFinishedIsReported() async throws {
        let rig = try UndoRig(.adaptive)
        defer { rig.cleanUp() }
        let blocker = rig.test.folder.appendingPathComponent(DiscardedVideo.folderName)
        try Data().write(to: blocker)
        try await rig.pauseWhileTheUndoIsLockedOut()
        #expect(rig.files().isEmpty)
        let status = await rig.recorder.statusLine()
        #expect(status == "paused, 1 discarded video could not be removed")
        try rig.writer.database.execute("COMMIT")
        await rig.recorder.stop()
    }

    @Test func anUnreadableMarkerFolderHidesVideoAndKeepsTrying() async throws {
        let rig = try UndoRig(.adaptive)
        defer { rig.cleanUp() }
        try await rig.pauseWhileTheUndoIsLockedOut()
        let folder = rig.test.folder.appendingPathComponent(DiscardedVideo.folderName).path
        func allow(_ mode: Int) throws {
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: folder)
        }
        try allow(0)
        defer { try? allow(0o700) }
        try rig.writer.database.execute("COMMIT")
        let status = await rig.recorder.statusLine()
        #expect(status == "paused, cannot check for discarded video that still needs removing")
        #expect(throws: (any Error).self) {
            try rig.writer.video.segments(from: .distantPast, to: .distantFuture)
        }
        try await Task.sleep(for: .milliseconds(400))
        #expect(await rig.recorder.removals != nil)
        #expect(try rig.rows() == 1)
        try allow(0o700)
        try await waitUntil { await rig.recorder.statusLine() == "paused" }
        #expect(try rig.rows() == 0)
        await rig.recorder.stop()
    }

    @Test func aSweepFinishesSeveralRemovalsAndNeverMarksThemAgain() throws {
        let rig = try UndoRig(.adaptive)
        defer { rig.cleanUp() }
        let gone = try [rig.save(displayID: 1), rig.save(displayID: 2)]
        let kept = try rig.save(displayID: 3)
        try rig.writer.database.execute("BEGIN IMMEDIATE")
        for segment in gone {
            #expect(throws: StorageError.self) {
                try rig.discarded.remove(segment.file, from: rig.context.database)
            }
        }
        let locked = rig.discarded.finish(in: rig.context.database)
        #expect(locked.removed == 0)
        #expect(locked.errors.count == 1)
        #expect(try rig.discarded.files() == gone.map(\.file).sorted())
        try rig.writer.database.execute("COMMIT")
        #expect(rig.discarded.finish(in: rig.context.database).removed == 2)
        #expect(try rig.writer.mediaFilePaths() == [kept.file])
        #expect(try rig.discarded.files().isEmpty)
    }

    @Test func otherFilesInTheMarkerFolderAreIgnored() throws {
        let rig = try UndoRig(.adaptive)
        defer { rig.cleanUp() }
        let folder = rig.test.folder.appendingPathComponent(DiscardedVideo.folderName)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in [".DS_Store", "2027-01-15.not-an-id", "x'.\(UUID().uuidString)"] {
            try Data().write(to: folder.appendingPathComponent(name))
        }
        let kept = try rig.save(displayID: 1)
        #expect(try rig.discarded.files().isEmpty)
        #expect(try rig.writer.video.segment(id: #require(kept.id)) == kept)
        #expect(try rig.sweep() == MediaSweepReport())
        #expect(try rig.rows() == 1)
    }
}
