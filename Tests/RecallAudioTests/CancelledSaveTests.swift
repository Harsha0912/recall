import Foundation
import RecallCore
import RecallProcessTestSupport
import Testing
import os

@testable import RecallAudio
@testable import RecallStorage

private struct CancellableCheck: SpeechCheck {
    let sawCancellation: OSAllocatedUnfairLock<Bool>

    func verdict(on samples: [Float]) async -> SpeechVerdict {
        guard Task.isCancelled else { return .speech }
        sawCancellation.withLock { $0 = true }
        return .unknown
    }
}

struct CancelledSaveTests {
    @Test(arguments: [false, true])
    func aCancelledTaskNeitherLosesAMicClipNorKeepsAPausedOne(pause: Bool) async throws {
        let base = try makeTestContext()
        defer { try? FileManager.default.removeItem(at: base.dataDirectory) }
        let url = base.dataDirectory.appendingPathComponent("busy.db")
        let keys = InMemoryKeyStore()
        let database = try RecallDatabase(databaseURL: url, keyStore: keys)
        let writer = try RecallDatabase(databaseURL: url, keyStore: keys)
        database.database.setBusyTimeout(milliseconds: 0)
        let sawCancellation = OSAllocatedUnfairLock(initialState: false)
        let retriedWhileCancelled = OSAllocatedUnfairLock(initialState: false)
        let mic = FakeAudioInput()
        let recorder = AudioRecorder(
            context: CaptureContext(
                config: base.config,
                hardware: base.hardware,
                database: database,
                mediaFiles: base.mediaFiles
            ),
            chunkHandler: CollectingHandler(),
            inputs: [.mic: mic],
            options: AudioRecorderOptions(streams: [.mic]),
            timing: .fast,
            workFolder: base.dataDirectory.appendingPathComponent("work"),
            watchesSleep: false,
            speechCheck: CancellableCheck(sawCancellation: sawCancellation),
            busyRetry: BusyRetry(attempts: 2) {
                retriedWhileCancelled.withLock { $0 = Task.isCancelled }
                try? writer.database.execute("COMMIT")
            }
        )
        try await recorder.start()
        mic.push(TestAudio.syllables(seconds: 5), startingAt: Date() - 5)
        try await waitUntil("the recorder to hold sound") { await recorder.isHoldingAudio() }
        try writer.database.execute("BEGIN IMMEDIATE")
        var state = RecordingState(paused: pause)
        state.isAway = !pause
        let stop = Task { [state] in
            withUnsafeCurrentTask { $0?.cancel() }
            await recorder.apply(state)
        }
        await stop.value
        if pause { try writer.database.execute("COMMIT") }

        #expect(sawCancellation.withLock { $0 } == !pause)
        #expect(retriedWhileCancelled.withLock { $0 } == !pause)
        let rows = try writer.audioSegments.segments(from: .distantPast, to: .distantFuture)
        #expect(rows.count == (pause ? 0 : 1))
        let folder = MediaFolder(dataDirectory: base.dataDirectory)
        #expect(MediaSweep.files(under: folder.root).count == rows.count)
        await recorder.stop()
    }
}
