import Foundation
import RecallCore
import RecallProcessTestSupport
import RecallStorage
import RecallTestSupport
import Testing
import os

@testable import RecallAudio
@testable import RecallKit

private actor Followed: CaptureSource {
    nonisolated let name: String
    private(set) var calls: [String] = []

    init(_ name: String) { self.name = name }

    func start() async throws {}
    func stop() async {}
    func apply(_ state: RecordingState) async { calls.append(state.paused ? "paused" : "on") }
    func statusLine() async -> String { "fine" }
    func discardBuffered() async {}
    func forget() { calls = [] }
}

private final class Tap: AudioInput, @unchecked Sendable {
    private let open = OSAllocatedUnfairLock<AudioSampleBatcher?>(initialState: nil)
    private let count = OSAllocatedUnfairLock(initialState: 0)
    private let isAway: @Sendable () -> Bool

    init(isAway: @escaping @Sendable () -> Bool) { self.isAway = isAway }

    var starts: Int { count.withLock { $0 } }

    func permission() -> AudioPermission { .granted }

    func start(
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        open.withLock { $0 = AudioSampleBatcher(isAway: isAway, deliver: onSamples) }
        count.withLock { $0 += 1 }
    }

    func stop() async {
        open.withLock {
            $0?.close()
            $0 = nil
        }
    }

    func discardHeld() { open.withLock { $0?.discard() } }

    func hear(_ level: Float, seconds: Double) {
        let loud = Array(repeating: level, count: Int(seconds * 16_000))
        let piece = AudioSamples(
            samples: Array(repeating: 0, count: 480) + loud,
            startedAt: Date(),
            heardAt: .now
        )
        open.withLock { $0 }?.add(piece)
    }
}

private final class Saved: AudioChunkHandler, Sendable {
    private let all = OSAllocatedUnfairLock(initialState: Set<Float>())
    var levels: Set<Float> { all.withLock { $0 } }
    func handle(_ chunk: AudioChunk) async throws {
        all.withLock { $0.formUnion(chunk.samples) }
    }
}

private func makeContext() throws -> CaptureContext {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-missed-pause-\(UUID().uuidString)")
    let key = DatabaseKey.random()
    return CaptureContext(
        config: RecallConfig(dataDirectory: folder),
        hardware: .heavy,
        database: try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore()),
        mediaFiles: LazyMediaFiles {
            try EncryptedFileStore(
                dataDirectory: folder,
                key: key,
                playbackFolder: folder.appendingPathComponent("playback")
            )
        }
    )
}

@Suite(.timeLimit(.minutes(4))) struct MissedPauseTests {
    @Test func aPauseOnlyTheMicrophoneSawDropsTheSoundInMemory() async throws {
        let context = try makeContext()
        defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
        let control = RecordingControl(dataDirectory: context.dataDirectory)
        try control.write(RecordingState())
        let pause = SavedPause(control: control)
        let tap = Tap(isAway: { pause.isPaused })
        let saved = Saved()
        let recorder = AudioRecorder(
            context: context,
            chunkHandler: saved,
            inputs: [.mic: tap],
            options: AudioRecorderOptions(streams: [.mic]),
            workFolder: context.dataDirectory.appendingPathComponent("work"),
            watchesSleep: false,
            isAway: { pause.isPaused },
            savedControl: { control.currentOrPaused() }
        )
        let live = LiveSources(sources: [recorder])
        let reports = OSAllocatedUnfairLock(initialState: [RecordingState]())
        pause.onPause { state in reports.withLock { $0.append(state) } }
        await live.start(control: control)
        try await waitUntil { tap.starts == 1 }
        tap.hear(0.7, seconds: 1.2)
        try await waitUntil { await recorder.isHoldingAudio() }
        #expect(await recorder.isHoldingAudio())

        try control.write(RecordingState(paused: true))
        tap.hear(0.5, seconds: 0.1)
        try control.write(RecordingState())
        let seen = reports.withLock { $0 }
        #expect(seen.map(\.paused) == [true])
        for state in seen { await live.pauseSeen(state) }

        try await waitUntil { await !recorder.isHoldingAudio() }
        #expect(await !recorder.isHoldingAudio())
        try await Task.sleep(for: .seconds(1))
        try await waitUntil {
            tap.hear(0.2, seconds: 1.2)
            return await recorder.isHoldingAudio()
        }
        await live.stop()
        await recorder.waitForChunkHandler()
        #expect(saved.levels.isDisjoint(with: [0.5, 0.7]))
        #expect(saved.levels.contains(0.2))
    }

    @Test(arguments: [1, 3], [false, true])
    func aPauseThatEndedBeforeTheRecordersNoticedStillReachesThem(times: Int, callMode: Bool)
        async throws
    {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-missed-pause-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let control = RecordingControl(dataDirectory: folder)
        try control.write(RecordingState(callMode: callMode))
        let sources = ["Screen text", "Audio", "Visual record"].map(Followed.init)
        let live = LiveSources(sources: sources)
        await live.start(control: control)
        for source in sources { await source.forget() }

        for _ in 0..<times {
            await live.controlChanged(
                control,
                seen: RecordingState(paused: true, callMode: callMode)
            )
        }
        for source in sources {
            try await waitUntil {
                let calls = await source.calls
                return calls.count { $0 == "paused" } == times && calls.last == "on"
            }
            let calls = await source.calls
            #expect(calls.count { $0 == "paused" } == times)
            #expect(calls.last == "on")
        }
        await live.controlChanged(control, seen: nil)
        try await Task.sleep(for: .milliseconds(300))
        for source in sources {
            #expect(await source.calls.count { $0 == "paused" } == times)
        }
        await live.stop()
    }

    @Test func eachSavedPauseIsReportedOnceEvenWhenItEndsAtOnce() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-missed-pause-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let control = RecordingControl(dataDirectory: folder)
        try control.write(RecordingState())
        let pause = SavedPause(control: control)
        let reports = OSAllocatedUnfairLock(initialState: 0)
        pause.onPause { state in if state.paused { reports.withLock { $0 += 1 } } }
        #expect(!pause.isPaused)
        for count in 1...3 {
            try control.write(RecordingState(paused: true))
            #expect(pause.isPaused)
            #expect(pause.isPaused)
            try control.write(RecordingState())
            #expect(!pause.isPaused)
            #expect(reports.withLock { $0 } == count)
        }
        try Data("{".utf8).write(to: control.fileURL)
        #expect(pause.isPaused)
        #expect(reports.withLock { $0 } == 3)
    }
}
