import Foundation
import RecallCore
import Testing
import os

@testable import RecallAudio
@testable import RecallStorage

private final class MeetingStorageInput: AudioInput {
    let authorization: AudioSavePermission

    init(_ authorization: AudioSavePermission) {
        self.authorization = authorization
    }

    func savePermission(generation: Int) -> AudioSavePermission { authorization }
    func permission() -> AudioPermission { .granted }

    func start(
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        onSamples(
            AudioSamples(samples: TestAudio.tone(seconds: 2), startedAt: Date(), heardAt: .now)
        )
    }

    func stop() async {}
}

struct MeetingStorageTests {
    private let app = ListedApp(processID: 10, bundleID: "com.example.meeting")

    enum Revocation: CaseIterable {
        case openingStore, duringInsert, afterCommit, none
    }

    @Test(arguments: Revocation.allCases)
    func storageAndTranscriptionRequireSeparateApproval(_ stage: Revocation) async throws {
        let context = try makeTestContext()
        defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
        let clock = TestClock(Date())
        let meeting = MeetingAudioPermission(now: { clock.instant })
        meeting.useManual(false)
        meeting.renew(app)
        let generation = meeting.generation
        let database = context.database
        let files = LazyMediaFiles {
            if stage == .openingStore { meeting.end() }
            return try context.mediaFiles.store()
        }
        let input = MeetingStorageInput(
            AudioSavePermission(automatic: true) {
                let rows = try? database.audioSegments.segments(
                    from: .distantPast,
                    to: .distantFuture
                )
                if rows?.isEmpty == false {
                    switch stage {
                    case .duringInsert:
                        database.database.whenCommitted {
                            Issue.record("Committed a row after the lease expired")
                        }
                        clock.set(clock.wall(at: 2.5))
                    case .afterCommit: database.database.whenCommitted { meeting.end() }
                    case .openingStore, .none: break
                    }
                }
                return meeting.allows(generation)
            }
        )
        let handler = CollectingHandler()
        let queue = ChunkQueue(handler: handler)
        let recorder = StreamRecorder(
            input: input,
            saver: AudioSegmentSaver(
                database: database,
                mediaFiles: files,
                workFolder: context.dataDirectory.appendingPathComponent("work")
            ),
            chunker: AudioChunker(stream: .system, detector: ThresholdDetector()),
            timing: .standard,
            previews: PreviewAudioGate(),
            isAway: { false }
        )
        await recorder.turnOn(sendingTo: queue)
        await recorder.turnOff(keepingOpenChunk: true)
        queue.finish()
        await queue.waitUntilDone()

        let rows = try database.audioSegments.segments(from: .distantPast, to: .distantFuture)
        let folder = MediaFolder(dataDirectory: context.dataDirectory)
        #expect(meeting.allows(generation) == (stage == .none))
        #expect(rows.count == (stage == .none ? 1 : 0))
        #expect(MediaSweep.files(under: folder.root).count == rows.count)
        #expect(PendingMediaRows.count(in: folder) == 0)
        #expect(handler.chunks.count == (stage == .none ? 1 : 0))
        if stage == .openingStore {
            #expect(!FileManager.default.fileExists(atPath: folder.root.path))
        }
    }

    enum ManualChange: CaseIterable, Sendable {
        case duringInsert, afterCommit, finalBusyAttempt
    }

    @Test(arguments: ManualChange.allCases, [false, true])
    func manualStorageRechecksPauseAfterContention(stage: ManualChange, pause: Bool)
        async throws
    {
        let context = try makeTestContext()
        defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
        let url = context.dataDirectory.appendingPathComponent("busy.db")
        let keys = InMemoryKeyStore()
        let database = try RecallDatabase(databaseURL: url, keyStore: keys)
        let writer = try RecallDatabase(databaseURL: url, keyStore: keys)
        database.database.setBusyTimeout(milliseconds: 0)
        let retried = OSAllocatedUnfairLock(initialState: false)
        let control = OSAllocatedUnfairLock(initialState: RecordingState(callMode: true))
        let change: @Sendable () -> Void = {
            control.withLock { $0 = RecordingState(paused: pause, callMode: pause) }
        }
        let system = SystemAudioInput(
            silencedApps: { AudioSilence(bundleIDs: []) },
            source: FakeSystemAudioSource(apps: []),
            savedControl: { control.withLock { $0 } },
            runningApps: { [] },
            refreshInterval: nil
        )
        let generation = system.bufferedGeneration
        system.beginBuffering(generation: generation)
        defer { system.endBuffering(generation: generation) }
        let permission = system.savePermission(generation: generation)
        let input = MeetingStorageInput(
            AudioSavePermission(automatic: false) {
                if stage == .finalBusyAttempt {
                    let allowed = permission.allows()
                    if retried.withLock({ $0 }) { change() }
                    return allowed
                }
                let rows = try? database.audioSegments.segments(
                    from: .distantPast,
                    to: .distantFuture
                )
                if rows?.isEmpty == false {
                    if stage == .afterCommit {
                        database.database.whenCommitted(change)
                    } else {
                        if pause {
                            database.database.whenCommitted {
                                Issue.record("Committed a paused manual chunk")
                            }
                        }
                        change()
                    }
                }
                return permission.allows()
            }
        )
        var saver = AudioSegmentSaver(
            database: database,
            mediaFiles: context.mediaFiles,
            workFolder: context.dataDirectory.appendingPathComponent("work")
        )
        try writer.database.execute("BEGIN IMMEDIATE")
        saver.busyRetry = BusyRetry(attempts: 2) {
            retried.withLock { $0 = true }
            if stage != .finalBusyAttempt { try? writer.database.execute("COMMIT") }
        }
        let handler = CollectingHandler()
        let queue = ChunkQueue(handler: handler)
        let recorder = StreamRecorder(
            input: input,
            saver: saver,
            chunker: AudioChunker(stream: .system, detector: ThresholdDetector()),
            timing: .standard,
            previews: PreviewAudioGate(),
            isAway: { false }
        )
        await recorder.turnOn(sendingTo: queue)
        await recorder.turnOff(keepingOpenChunk: true)
        queue.finish()
        await queue.waitUntilDone()
        if stage == .finalBusyAttempt { try writer.database.execute("COMMIT") }
        #expect(retried.withLock { $0 })
        #expect(control.withLock { $0 } == RecordingState(paused: pause, callMode: pause))
        let files = try context.mediaFiles.store()
        let pending = stage == .finalBusyAttempt && !pause ? 1 : 0
        #expect(PendingMediaRows.count(in: files.folder) == pending)
        #expect(PendingMediaRows.recover(into: database, files: files).recovered == pending)
        let rows = try database.audioSegments.segments(from: .distantPast, to: .distantFuture)
        #expect(rows.count == (pause ? 0 : 1))
        #expect(MediaSweep.files(under: files.folder.root).count == rows.count)
        #expect(handler.chunks.count == (pause || stage == .finalBusyAttempt ? 0 : 1))
    }

    enum Contention: CaseIterable {
        case denied, expired, stillBusy, renewed, manual, microphone
    }

    @Test(arguments: Contention.allCases)
    func onlyManualAndMicrophoneSavesCanBeRecovered(_ outcome: Contention) throws {
        let context = try makeTestContext()
        defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
        let url = context.dataDirectory.appendingPathComponent("busy.db")
        let keys = InMemoryKeyStore()
        let database = try RecallDatabase(databaseURL: url, keyStore: keys)
        let writer = try RecallDatabase(databaseURL: url, keyStore: keys)
        database.database.setBusyTimeout(milliseconds: 0)
        let clock = TestClock(Date())
        let source = FakeSystemAudioSource(apps: [app])
        let input = SystemAudioInput(
            silencedApps: { AudioSilence(bundleIDs: []) },
            source: source,
            runningApps: { source.listed },
            now: { clock.instant },
            refreshInterval: nil
        )
        input.meeting.useManual(outcome == .manual)
        input.meeting.renew(app)
        let recordingInput: any AudioInput = outcome == .microphone ? FakeAudioInput() : input
        let permission = recordingInput.savePermission(
            generation: recordingInput.bufferedGeneration
        )
        let chunk = AudioChunk(
            stream: outcome == .microphone ? .mic : .system,
            startedAt: clock.now,
            samples: TestAudio.syllables(seconds: 1)
        )
        var saver = AudioSegmentSaver(
            database: database,
            mediaFiles: context.mediaFiles,
            workFolder: context.dataDirectory.appendingPathComponent("work")
        )
        try writer.database.execute("BEGIN IMMEDIATE")
        saver.busyRetry = BusyRetry(attempts: 2) { [app] in
            switch outcome {
            case .denied: source.setPermission(.missing("Screen Recording"))
            case .expired:
                clock.set(clock.wall(at: 2.5))
                return
            case .renewed:
                clock.set(clock.wall(at: 2))
                input.meeting.renew(app, continuing: true)
                clock.set(clock.wall(at: 3))
            case .stillBusy, .manual, .microphone: return
            }
            try? writer.database.execute("COMMIT")
        }
        switch outcome {
        case .denied, .expired:
            #expect(throws: CancellationError.self) {
                try saver.save(chunk, permission: permission)
            }
            if outcome == .expired { try writer.database.execute("COMMIT") }
        case .renewed:
            let saved = try saver.save(chunk, permission: permission)
            #expect(saved.id != nil)
        case .stillBusy, .manual, .microphone:
            #expect(throws: StorageError.self) { try saver.save(chunk, permission: permission) }
            try writer.database.execute("COMMIT")
        }

        let store = try context.mediaFiles.store()
        let recoverable = outcome == .manual || outcome == .microphone
        #expect(PendingMediaRows.count(in: store.folder) == (recoverable ? 1 : 0))
        let report = PendingMediaRows.recover(into: database, files: store)
        #expect(report.recovered == (recoverable ? 1 : 0))
        let rows = try database.audioSegments.segments(from: .distantPast, to: .distantFuture)
        #expect(rows.map(\.stream) == (recoverable || outcome == .renewed ? [chunk.stream] : []))
        #expect(MediaSweep.files(under: store.folder.root).count == rows.count)
    }
}
