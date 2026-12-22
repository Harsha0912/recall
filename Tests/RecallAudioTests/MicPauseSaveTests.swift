import Foundation
import RecallCore
import Testing
import os

@testable import RecallAudio
@testable import RecallStorage

private struct MicSaveRig {
    let context: CaptureContext
    let writer: RecallDatabase
    let mic = FakeAudioInput()
    let handler = CollectingHandler()
    let recorder: AudioRecorder
    let paused: OSAllocatedUnfairLock<Bool>
    let deleteRequest: OSAllocatedUnfairLock<Date?>
    let busySaves: OSAllocatedUnfairLock<Int>
    let onRetry: OSAllocatedUnfairLock<@Sendable (Int) -> Void>
    let onCheck: OSAllocatedUnfairLock<@Sendable () -> Void>
    let start = Date() - 100

    init() throws {
        let base = try makeTestContext()
        let url = base.dataDirectory.appendingPathComponent("busy.db")
        let keys = InMemoryKeyStore()
        let database = try RecallDatabase(databaseURL: url, keyStore: keys)
        writer = try RecallDatabase(databaseURL: url, keyStore: keys)
        database.database.setBusyTimeout(milliseconds: 0)
        writer.database.setBusyTimeout(milliseconds: 0)
        context = CaptureContext(
            config: base.config,
            hardware: base.hardware,
            database: database,
            mediaFiles: base.mediaFiles
        )
        let paused = OSAllocatedUnfairLock(initialState: false)
        let deleteRequest = OSAllocatedUnfairLock<Date?>(initialState: nil)
        let busySaves = OSAllocatedUnfairLock(initialState: 0)
        let onRetry = OSAllocatedUnfairLock<@Sendable (Int) -> Void>(initialState: { _ in })
        let onCheck = OSAllocatedUnfairLock<@Sendable () -> Void>(initialState: {})
        self.paused = paused
        self.deleteRequest = deleteRequest
        self.busySaves = busySaves
        self.onRetry = onRetry
        self.onCheck = onCheck
        recorder = AudioRecorder(
            context: context,
            chunkHandler: handler,
            inputs: [.mic: mic],
            options: AudioRecorderOptions(streams: [.mic]),
            timing: .fast,
            workFolder: base.dataDirectory.appendingPathComponent("work"),
            watchesSleep: false,
            busyRetry: BusyRetry(attempts: 2) {
                let save = busySaves.withLock { count in
                    count += 1
                    return count
                }
                onRetry.withLock { $0 }(save)
            },
            savedControl: {
                onCheck.withLock { $0 }()
                return RecordingState(
                    paused: paused.withLock { $0 },
                    discardBuffersRequestedAt: deleteRequest.withLock { $0 }
                )
            }
        )
    }

    func lock() throws { try writer.database.execute("BEGIN IMMEDIATE") }
    func unlock() throws { try writer.database.execute("COMMIT") }

    func speak(seconds: Double) {
        mic.push(TestAudio.syllables(seconds: seconds), startingAt: start)
    }

    func rows() throws -> [AudioSegment] {
        try writer.audioSegments.segments(from: .distantPast, to: .distantFuture)
    }

    func files() -> Int {
        MediaSweep.files(under: MediaFolder(dataDirectory: context.dataDirectory).root).count
    }

    func restart() throws -> MediaSweepReport {
        try MediaSweep(
            database: writer,
            mediaFolder: MediaFolder(dataDirectory: context.dataDirectory),
            playbackFolder: context.dataDirectory.appendingPathComponent("playback"),
            mediaFiles: context.mediaFiles
        ).run()
    }

    func remove() { try? FileManager.default.removeItem(at: context.dataDirectory) }
}

private final class StopTask: Sendable {
    private let task = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

    func begin(_ work: @escaping @Sendable () async -> Void) {
        task.withLock { $0 = $0 ?? Task { await work() } }
    }

    func finish() async -> Bool {
        guard await eventually({ self.task.withLock { $0 } != nil }) else { return false }
        await task.withLock { $0 }?.value
        return true
    }
}

struct MicPauseSaveTests {
    @Test(arguments: [false, true])
    func aPauseDropsTheMicClipStillBeingSaved(databaseFreesUp: Bool) async throws {
        let rig = try MicSaveRig()
        defer { rig.remove() }
        let pause = StopTask()
        let (recorder, writer, paused) = (rig.recorder, rig.writer, rig.paused)
        rig.onRetry.withLock {
            $0 = { _ in
                paused.withLock { $0 = true }
                if databaseFreesUp { try? writer.database.execute("COMMIT") }
                pause.begin { await recorder.apply(RecordingState(paused: true)) }
            }
        }
        try await recorder.start()
        try rig.lock()
        rig.speak(seconds: 31)
        #expect(await pause.finish())
        if !databaseFreesUp { try rig.unlock() }

        #expect(rig.files() == 0)
        #expect(try rig.restart().recovered == 0)
        #expect(try rig.rows().isEmpty)
        #expect(rig.files() == 0)
        await recorder.stop()
        #expect(rig.handler.chunks.isEmpty)
        #expect(recorder.lastSavedMicrophoneEnd == nil)
    }

    @Test func aPauseUndoneRightAwayStillDropsTheClipBeingSaved() async throws {
        let rig = try MicSaveRig()
        defer { rig.remove() }
        let saves = rig.recorder.micSaves
        rig.onRetry.withLock { $0 = { _ in saves.discardSaves() } }
        try await rig.recorder.start()
        try rig.lock()
        rig.speak(seconds: 31)
        #expect(await eventually { rig.busySaves.withLock { $0 } == 1 })
        await rig.recorder.apply(RecordingState(paused: true))
        try rig.unlock()
        #expect(rig.files() == 0)
        #expect(try rig.restart().recovered == 0)

        await rig.recorder.apply(RecordingState())
        rig.speak(seconds: 31)
        #expect(await eventually { rig.handler.chunks.count == 1 })
        #expect(try rig.rows().count == 1)
        await rig.recorder.stop()
    }

    @Test func pausingAndDeletingRecentAudioStopMicSavesAndOtherStopsDoNot() async throws {
        let rig = try MicSaveRig()
        defer { rig.remove() }
        let saves = rig.recorder.micSaves
        try await rig.recorder.start()
        var away = RecordingState()
        away.isAway = true
        await rig.recorder.apply(away)
        await rig.recorder.apply(RecordingState())
        #expect(saves.discardRequests == 0)
        await rig.recorder.apply(RecordingState(paused: true))
        #expect(saves.discardRequests == 1)
        await rig.recorder.apply(RecordingState())
        rig.deleteRequest.withLock { $0 = Date() + 3600 }
        await rig.recorder.discardBuffered()
        #expect(saves.discardRequests == 2)
        rig.mic.push(TestAudio.syllables(seconds: 31), startingAt: Date())
        #expect(await eventually { rig.handler.chunks.count == 1 })
        await rig.recorder.stop()
    }

    @Test(arguments: [false, true])
    func aDeleteCommandDropsMicClipsFromBeforeItUntilTheRecorderAnswers(
        databaseFreesUp: Bool
    ) async throws {
        let rig = try MicSaveRig()
        defer { rig.remove() }
        let (writer, deleteRequest) = (rig.writer, rig.deleteRequest)
        rig.onRetry.withLock {
            $0 = { _ in
                deleteRequest.withLock { $0 = Date() }
                if databaseFreesUp { try? writer.database.execute("COMMIT") }
            }
        }
        try await rig.recorder.start()
        try rig.lock()
        rig.speak(seconds: 61)
        #expect(await eventually { rig.busySaves.withLock { $0 } == 1 })
        await rig.recorder.stop()
        if !databaseFreesUp { try rig.unlock() }

        #expect(rig.files() == 0)
        #expect(try rig.restart().recovered == 0)
        #expect(try rig.rows().isEmpty)
        #expect(rig.handler.chunks.isEmpty)

        try await rig.recorder.start()
        rig.speak(seconds: 31)
        #expect(await eventually { rig.handler.chunks.count == 1 })
        await rig.recorder.stop()
    }

    enum KeptStop: CaseIterable, Sendable {
        case away, sleep, quit
    }

    @Test(arguments: KeptStop.allCases, [false, true])
    func otherStopsKeepTheMicClipStillBeingSaved(_ stop: KeptStop, databaseFreesUp: Bool)
        async throws
    {
        let rig = try MicSaveRig()
        defer { rig.remove() }
        let stopping = StopTask()
        let (recorder, writer) = (rig.recorder, rig.writer)
        rig.onRetry.withLock {
            $0 = { _ in
                if databaseFreesUp { try? writer.database.execute("COMMIT") }
                stopping.begin {
                    switch stop {
                    case .away:
                        var state = RecordingState()
                        state.isAway = true
                        await recorder.apply(state)
                    case .sleep: await recorder.setAsleep(true, start: 1)
                    case .quit: await recorder.stop()
                    }
                }
            }
        }
        try await recorder.start()
        try rig.lock()
        rig.speak(seconds: 31)
        #expect(await stopping.finish())
        if !databaseFreesUp { try rig.unlock() }
        #expect(try rig.restart().errors == [])

        let first = try #require(try rig.rows().first)
        #expect(abs(first.startedAt.timeIntervalSince(rig.start)) < 1)
        await recorder.stop()
    }

    @Test func aPauseKeepsAnEarlierClipThatIsWaitingToBeSaved() async throws {
        let rig = try MicSaveRig()
        defer { rig.remove() }
        let pause = StopTask()
        let (recorder, paused) = (rig.recorder, rig.paused)
        rig.onRetry.withLock {
            $0 = { save in
                guard save == 2 else { return }
                paused.withLock { $0 = true }
                pause.begin { await recorder.apply(RecordingState(paused: true)) }
            }
        }
        try await recorder.start()
        try rig.lock()
        rig.speak(seconds: 61)
        #expect(await pause.finish())
        try rig.unlock()

        #expect(rig.files() == 2)
        #expect(try rig.restart().recovered == 1)
        let rows = try rig.rows()
        #expect(rows.count == 1)
        let first = try #require(rows.first)
        #expect(abs(first.startedAt.timeIntervalSince(rig.start)) < 1)
        await recorder.stop()
    }

    @Test func aPauseWhileTheRecoveryNoteIsWrittenRemovesTheNoteAndTheClip() async throws {
        let rig = try MicSaveRig()
        defer { rig.remove() }
        let paused = rig.paused
        let folder = MediaFolder(dataDirectory: rig.context.dataDirectory)
        let noted = OSAllocatedUnfairLock(initialState: false)
        rig.onCheck.withLock {
            $0 = {
                guard PendingMediaRows.count(in: folder) > 0 else { return }
                noted.withLock { $0 = true }
                paused.withLock { $0 = true }
            }
        }
        try await rig.recorder.start()
        try rig.lock()
        rig.speak(seconds: 31)
        #expect(await eventually { noted.withLock { $0 } })
        await rig.recorder.apply(RecordingState(paused: true))
        try rig.unlock()

        #expect(rig.files() == 0)
        #expect(try rig.restart().recovered == 0)
        #expect(try rig.rows().isEmpty)
        await rig.recorder.stop()
    }

    @Test func aPauseRightAfterTheSaveRemovesTheAudioEvenWhileTheDatabaseIsBusy() async throws {
        let rig = try MicSaveRig()
        defer { rig.remove() }
        let (database, writer, paused) = (rig.context.database, rig.writer, rig.paused)
        let landed = OSAllocatedUnfairLock(initialState: false)
        rig.onCheck.withLock {
            $0 = {
                let rows = try? database.audioSegments.segments(
                    from: .distantPast,
                    to: .distantFuture
                )
                guard rows?.isEmpty == false, !landed.withLock({ $0 }) else { return }
                database.database.whenCommitted {
                    try? writer.database.execute("BEGIN IMMEDIATE")
                    paused.withLock { $0 = true }
                    landed.withLock { $0 = true }
                }
            }
        }
        try await rig.recorder.start()
        rig.speak(seconds: 31)
        #expect(await eventually { landed.withLock { $0 } })
        await rig.recorder.apply(RecordingState(paused: true))

        #expect(rig.files() == 0)
        #expect(try rig.rows().count == 1)
        try rig.unlock()
        await rig.recorder.apply(RecordingState(paused: true))
        #expect(try rig.rows().isEmpty)
        await rig.recorder.stop()
        #expect(rig.handler.chunks.isEmpty)
    }
}
