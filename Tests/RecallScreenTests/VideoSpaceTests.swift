import Foundation
import RecallCore
import RecallProcessTestSupport
import RecallStorage
import Testing

@testable import RecallScreen

private final class SpaceReadings: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: Int64?
    private var control = RecordingState()
    private var away = false
    private var awake = true
    private var sequence: [Int64?] = []

    init(_ available: Int64?) { bytes = available }

    func set(_ bytes: Int64?, then later: [Int64?] = []) {
        lock.withLock {
            self.bytes = bytes
            sequence = later
        }
    }

    func read(_ folder: URL) -> Int64? {
        lock.withLock {
            defer { if !sequence.isEmpty { bytes = sequence.removeFirst() } }
            return bytes
        }
    }

    func setControl(_ state: RecordingState, away: Bool = false, awake: Bool = true) {
        lock.withLock {
            control = state
            self.away = away
            self.awake = awake
        }
    }

    func recorder(
        _ test: VisualTestFolder,
        source: any FrameSource,
        interval: Duration = .seconds(120)
    ) -> FrameRecorder {
        FrameRecorder(
            context: test.context,
            source: source,
            frontWindow: FakeFrontWindow(),
            segmentDuration: 300,
            now: { moment(301) },
            makeEncoder: nil,
            displaysAwake: { self.lock.withLock { self.awake } },
            isAway: { self.lock.withLock { self.away } },
            videoSpace: VideoSpace(interval: interval, available: read),
            savedControl: { self.lock.withLock { self.control } }
        )
    }
}

@Suite struct VideoSpaceTests {
    @Test func onlyConfirmedRoomReleasesALowOrUnknownDiskHold() async throws {
        let test = try VisualTestFolder()
        defer { try? FileManager.default.removeItem(at: test.folder) }
        let source = FakeFrameSource()
        let readings = SpaceReadings(nil)
        let recorder = readings.recorder(test, source: source)
        try await recorder.start()
        #expect(await recorder.statusLine().contains("cannot check disk space"))
        for reading in [-1, 0, VideoSpace.stop - 1, VideoSpace.stop, VideoSpace.resume - 1] {
            readings.set(reading)
            await recorder.checkVideoSpace()
            #expect(await source.startCount == 0)
        }
        #expect(await recorder.statusLine().hasPrefix("stopped (low disk space"))
        readings.set(VideoSpace.resume)
        await recorder.checkVideoSpace()
        #expect(await source.startCount == 1)
        readings.set(VideoSpace.stop)
        await recorder.checkVideoSpace()
        #expect(await source.stopCount == 0)
        readings.set(nil)
        await recorder.checkVideoSpace()
        #expect(await source.stopCount == 1)
        #expect(await recorder.statusLine().contains("cannot check disk space"))
        readings.set(VideoSpace.resume - 1)
        await recorder.stop()
        try await recorder.start()
        #expect(await source.startCount == 1)
        readings.set(VideoSpace.resume)
        await recorder.checkVideoSpace()
        #expect(await source.startCount == 2)
        #expect(await recorder.statusLine().contains("disk space gap from"))
        await recorder.stop()
    }

    @Test func recoveryWaitsForLiveAndSavedPermissionToRecord() async throws {
        let test = try VisualTestFolder()
        defer { try? FileManager.default.removeItem(at: test.folder) }
        let source = FakeFrameSource()
        let readings = SpaceReadings(0)
        let recorder = readings.recorder(test, source: source)
        try await recorder.start()
        readings.set(VideoSpace.resume)
        var locked = RecordingState()
        locked.isAway = true
        var asleep = RecordingState()
        asleep.screenAway = true
        var changed = RecordingState()
        changed.visualTrial = VisualTrial(steadySampling: true)
        let disabled = RecordingState(visualRecordEnabled: false)
        for control in [RecordingState(paused: true), disabled, locked, asleep, changed] {
            readings.setControl(control)
            await recorder.checkVideoSpace()
            #expect(await source.startCount == 0)
        }
        readings.setControl(RecordingState(), away: true)
        await recorder.checkVideoSpace()
        #expect(await source.startCount == 0)
        readings.setControl(RecordingState(), awake: false)
        await recorder.checkVideoSpace()
        #expect(await source.startCount == 0)
        readings.setControl(RecordingState())
        for state in [RecordingState(paused: true), disabled, locked, asleep] {
            await recorder.apply(state)
            await recorder.checkVideoSpace()
            #expect(await source.startCount == 0)
            #expect(await recorder.spaceWatch == nil)
        }
        await recorder.stop()
        await recorder.apply(RecordingState())
        await recorder.checkVideoSpace()
        #expect(await source.startCount == 0)
        try await recorder.start()
        #expect(await source.startCount == 1)
        await recorder.stop()
    }

    @Test func aRunningSourceStopsAndRecoversWithoutAnotherFrameOrUserAction() async throws {
        let test = try VisualTestFolder()
        defer { try? FileManager.default.removeItem(at: test.folder) }
        let source = FakeFrameSource()
        let readings = SpaceReadings(VideoSpace.stop)
        let recorder = readings.recorder(test, source: source, interval: .milliseconds(20))
        try await recorder.start()
        await source.send(squareFrame(x: 0, at: 1))
        try await waitUntil { await recorder.frameCounts().kept == 1 }
        readings.set(VideoSpace.stop - 1)
        try await waitUntil { await recorder.frameCounts().segmentsSaved == 1 }
        #expect(await source.stopCount == 1)
        #expect(await recorder.statusLine().contains("resumes at 6 GB"))
        #expect(await recorder.saveBuffered(capturedIn: [moment(0)...moment(4)]) == nil)
        await source.send(squareFrame(x: 100, at: 2))
        let rows = test.context.database.video
        let before = try #require(try rows.frame(nearest: moment(1)))
        readings.set(VideoSpace.resume)
        try await waitUntil { await source.startCount == 2 }
        await source.send(squareFrame(x: 0, at: 302))
        try await waitUntil { await recorder.frameCounts().kept == 2 }
        await recorder.stop()
        #expect(
            try rows.frames(from: .distantPast, to: .distantFuture).map(\.capturedAt) == [
                moment(1), moment(302),
            ]
        )
        #expect(try rows.frame(nearest: moment(1)) == before)
        #expect(await recorder.spaceWatch == nil)
    }

    @Test func finalCheckIsPerDisplayAndDoesNotCreateASecondCopyOrAClaim() async throws {
        let test = try VisualTestFolder()
        defer { try? FileManager.default.removeItem(at: test.folder) }
        let source = FakeFrameSource()
        let readings = SpaceReadings(VideoSpace.resume)
        let recorder = readings.recorder(test, source: source)
        var state = RecordingState()
        state.visualTrial = VisualTrial(steadySampling: true)
        readings.setControl(state)
        await recorder.apply(state)
        try await recorder.start()
        for display: UInt32 in [1, 2] {
            await recorder.handle(squareFrame(x: 0, at: 1, displayID: display))
        }
        readings.set(VideoSpace.stop - 1, then: [VideoSpace.reserve + 50_000_000, 100])
        await recorder.checkVideoSpace()
        let counts = await recorder.frameCounts()
        #expect(counts.kept == 2)
        #expect(counts.segmentsSaved == 1)
        #expect(await recorder.videoGap.unsavedFrames == 1)
        #expect(try test.context.database.video.frameCount() == 1)
        #expect(test.allFiles().filter { $0.hasSuffix(".mp4.enc") }.count == 1)
        #expect(test.allFiles().filter { $0.hasSuffix(".cov.enc") }.count == 1)
        #expect(!test.allFiles().contains { $0.hasSuffix(".partial") })
        readings.set(VideoSpace.resume)
        await recorder.checkVideoSpace()
        #expect(await source.startCount == 2)
        #expect(await recorder.statusLine().contains("1 buffered frame not saved"))
        #expect(await recorder.statusLine().contains(moment(1).ISO8601Format()))
        await recorder.stop()
    }

    @Test func aFinalUnknownReadingBlocksLocalAndOrdinaryVideo() async throws {
        let test = try VisualTestFolder()
        defer { try? FileManager.default.removeItem(at: test.folder) }
        let source = FakeFrameSource()
        let readings = SpaceReadings(VideoSpace.resume)
        let recorder = readings.recorder(test, source: source)
        var state = RecordingState()
        state.visualTrial = VisualTrial(steadySampling: true, keepUnreadAddressLocally: true)
        readings.setControl(state)
        await recorder.apply(state)
        try await recorder.start()
        await recorder.handle(squareFrame(x: 0, at: 1))
        var local = squareFrame(x: 120, at: 2, displayID: 2)
        local.visibility = .localOnly(windowIDs: [1])
        await recorder.handle(local)
        readings.set(nil)
        await recorder.saveOpenSegments(endingAt: moment(4))
        try await waitUntil { await source.stopCount == 1 }
        #expect(await recorder.videoGap.unsavedFrames == 2)
        #expect(await recorder.statusLine().contains("cannot check disk space"))
        #expect(
            try test.context.database.video.segments(from: .distantPast, to: .distantFuture).isEmpty
        )
        #expect(!test.allFiles().contains { $0.hasSuffix(".enc") })
        await recorder.stop()
    }

    @Test func anAdmittedLocalMovieStaysPrivateAcrossRecovery() async throws {
        let test = try VisualTestFolder()
        defer { try? FileManager.default.removeItem(at: test.folder) }
        let readings = SpaceReadings(VideoSpace.resume)
        let recorder = readings.recorder(test, source: FakeFrameSource())
        var state = RecordingState()
        state.visualTrial = VisualTrial(steadySampling: true, keepUnreadAddressLocally: true)
        readings.setControl(state)
        await recorder.apply(state)
        try await recorder.start()
        var local = squareFrame(x: 120, at: 1)
        local.visibility = .localOnly(windowIDs: [1])
        await recorder.handle(local)
        readings.set(VideoSpace.stop - 1)
        await recorder.checkVideoSpace()
        #expect(await recorder.frameCounts().localOnlySegmentsSaved == 1)
        readings.set(VideoSpace.resume)
        await recorder.checkVideoSpace()
        await recorder.handle(squareFrame(x: 120, at: 302))
        var attributed = squareFrame(x: 160, at: 303)
        attributed.shareApps = VisibleApps(bundleIDs: ["example.editor"], browserWindows: 0)
        await recorder.handle(attributed)
        await recorder.stop()
        let database = test.context.database
        let reader = CoverageReader(database: database, files: test.context.mediaFiles)
        let kept = try reader.localOnlyFrames(from: .distantPast, to: .distantFuture)
        try #require(kept.count == 1)
        #expect(kept[0].restriction.isLocalOnly)
        let rows = try database.video.frames(from: .distantPast, to: .distantFuture)
        try #require(rows.map(\.capturedAt) == [moment(302), moment(303)])
        #expect(try reader.shareVerdict(for: rows[0]) == .refused(.unattributed))
        guard case .allowed = try reader.shareVerdict(for: rows[1]) else {
            Issue.record("The recovered frame has no valid proof")
            return
        }
    }

    @Test func theFinalReserveIncludesAllEncryptedChunksAndSpaceForTheDatabase() throws {
        let test = try VisualTestFolder()
        defer { try? FileManager.default.removeItem(at: test.folder) }
        let files = try EncryptedFileStore(dataDirectory: test.folder, key: test.key, chunkSize: 16)
        let readings = SpaceReadings(nil)
        let space = VideoSpace(available: readings.read)
        for size in [0, 1, 15, 16, 17, 32, 33, 511] {
            let path = try files.write(
                Data(repeating: 1, count: size),
                kind: .video,
                startedAt: moment(0),
                fileExtension: "mp4"
            )
            let bytes = Int64(try files.folder.url(for: path).fileSize())
            #expect(files.encryptedBytes(for: size) == bytes)
            let floor = VideoSpace.reserve + VideoSpace.ancillaryBytes + bytes
            readings.set(floor - 1)
            #expect(throws: VideoSpace.Hold.low) {
                try space.checkWrite(movieBytes: size, files: files)
            }
            readings.set(floor)
            #expect(try space.checkWrite(movieBytes: size, files: files) == .low)
            readings.set(VideoSpace.stop + bytes)
            #expect(try space.checkWrite(movieBytes: size, files: files) == nil)
        }
        #expect(files.encryptedBytes(for: Int.max) == nil)
        #expect(files.encryptedBytes(for: -1) == nil)
        #expect(VideoSpace.failure(POSIXError(.ENOSPC)) == .low)
        #expect(VideoSpace.failure(CocoaError(.fileWriteOutOfSpace)) == .low)
        #expect(VideoSpace.failure(StorageError.sqlite(code: 13, message: "full")) == .low)
        #expect(VideoSpace.failure(POSIXError(.EACCES)) == nil)
    }
}

private actor RecoveringFrameSource: FrameSource {
    let gate = EncoderGate()
    private(set) var starts = 0
    private(set) var stops = 0

    func start(
        settings: FrameSourceSettings,
        onFrame: @escaping @Sendable (ScreenFrame) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        starts += 1
        onFrame(squareFrame(x: 120, at: 5))
        await gate.passThrough()
    }

    func stop() async { stops += 1 }
}

extension VideoSpaceTests {
    @Test func aPauseWhileTheLowSpaceStopFinishesCannotPublishTheOpenMovie() async throws {
        let test = try VisualTestFolder()
        defer { try? FileManager.default.removeItem(at: test.folder) }
        let source = FakeFrameSource()
        let readings = SpaceReadings(VideoSpace.resume)
        let gate = EncoderGate(holdFinish: true)
        defer { gate.open() }
        let recorder = FrameRecorder(
            context: test.context,
            source: source,
            frontWindow: FakeFrontWindow(),
            segmentDuration: 300,
            now: { moment(12) },
            makeEncoder: { HoldingEncoder(width: $0, height: $1, gate: gate) },
            videoSpace: VideoSpace(available: readings.read)
        )
        try await recorder.start()
        await recorder.handle(squareFrame(x: 0, at: 0))
        readings.set(VideoSpace.stop - 1)
        let stopping = Task { await recorder.checkVideoSpace() }
        try await waitUntil { gate.isHolding }
        try #require(gate.isHolding)
        let pause = Task { await recorder.apply(RecordingState(paused: true)) }
        try await waitUntil { await recorder.statusLine() == "paused" }
        gate.open()
        await stopping.value
        await pause.value
        readings.set(VideoSpace.resume)
        await recorder.checkVideoSpace()
        #expect(await source.startCount == 1)
        #expect(try test.context.database.video.frameCount() == 0)
        #expect(!test.allFiles().contains { $0.hasSuffix(".enc") })
        await recorder.stop()
    }

    enum Interruption: CaseIterable {
        case optOut, pause, asleep, changedTrial, unavailable, discarded
    }

    @Test(arguments: Interruption.allCases)
    func interruptedRecoveryRejectsTheSourceAndItsFirstFrame(_ reason: Interruption) async throws {
        let test = try VisualTestFolder()
        defer { try? FileManager.default.removeItem(at: test.folder) }
        let source = RecoveringFrameSource()
        let gate = source.gate
        defer { gate.open() }
        let readings = SpaceReadings(VideoSpace.stop - 1)
        let recorder = readings.recorder(test, source: source)
        try await recorder.start()
        readings.set(VideoSpace.resume)
        let recovery = Task { await recorder.checkVideoSpace() }
        try await waitUntil { gate.isHolding }
        try #require(gate.isHolding)
        switch reason {
        case .optOut: readings.setControl(RecordingState(visualRecordEnabled: false))
        case .pause: readings.setControl(RecordingState(paused: true))
        case .asleep: readings.setControl(RecordingState(), awake: false)
        case .changedTrial:
            var state = RecordingState()
            state.visualTrial = VisualTrial(steadySampling: true)
            readings.setControl(state)
        case .unavailable: readings.set(nil)
        case .discarded: await recorder.discardBuffered()
        }
        gate.open()
        await recovery.value
        #expect(await source.stops == 1)
        #expect(await !recorder.capturing)
        if reason != .discarded { await recorder.checkVideoSpace() }
        #expect(await source.starts == 1)
        await recorder.stop()
        #expect(try test.context.database.video.frameCount() == 0)
        #expect(!test.allFiles().contains { $0.hasSuffix(".enc") })
    }
}

@Test func cleaningACopyForABackupLeavesVideoRoomToGoOn() {
    #expect(RecallDatabase.spaceLeftFree >= VideoSpace.resume + VideoSpace.reserve)
}
