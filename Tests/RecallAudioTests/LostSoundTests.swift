import Foundation
import RecallCore
import Testing
import os

@testable import RecallAudio
@testable import RecallStorage

private final class CountingInput: AudioInput {
    let samples = TestAudio.tone(seconds: 2)
    let missedSamples = OSAllocatedUnfairLock(initialState: 0)

    func permission() -> AudioPermission { .granted }

    func start(
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        onSamples(AudioSamples(samples: samples, startedAt: Date(), heardAt: .now))
    }

    func stop() async {}

    func missed(_ samples: ArraySlice<Float>) {
        missedSamples.withLock { $0 += samples.count }
    }
}

struct LostSoundTests {
    enum Save: CaseIterable, Sendable {
        case works, keptForLater, noteFails, cannotOpenStorage
    }

    @Test(arguments: Save.allCases)
    func theMicrophoneReportsOnlyClipsThatAreGone(_ save: Save) async throws {
        let base = try makeTestContext()
        let folder = MediaFolder(dataDirectory: base.dataDirectory).root
        defer {
            Self.setWritable(true, under: folder)
            try? FileManager.default.removeItem(at: base.dataDirectory)
        }
        let url = base.dataDirectory.appendingPathComponent("busy.db")
        let keys = InMemoryKeyStore()
        let database = try RecallDatabase(databaseURL: url, keyStore: keys)
        let writer = try RecallDatabase(databaseURL: url, keyStore: keys)
        database.database.setBusyTimeout(milliseconds: 0)
        let mic = FakeAudioInput()
        let recorder = AudioRecorder(
            context: CaptureContext(
                config: base.config,
                hardware: base.hardware,
                database: database,
                mediaFiles: save == .cannotOpenStorage
                    ? LazyMediaFiles { throw CocoaError(.fileWriteOutOfSpace) }
                    : base.mediaFiles
            ),
            chunkHandler: CollectingHandler(),
            inputs: [.mic: mic],
            options: AudioRecorderOptions(streams: [.mic]),
            timing: .fast,
            workFolder: base.dataDirectory.appendingPathComponent("work"),
            watchesSleep: false,
            busyRetry: BusyRetry(attempts: 2) {
                if save == .noteFails { Self.setWritable(false, under: folder) }
            }
        )
        let lost = OSAllocatedUnfairLock<[ClosedRange<Date>]>(initialState: [])
        recorder.onMicrophoneLoss { range in lost.withLock { $0.append(range) } }
        try await recorder.start()
        let busy = save == .keptForLater || save == .noteFails
        if busy { try writer.database.execute("BEGIN IMMEDIATE") }
        let start = Date() - 10
        mic.push(TestAudio.syllables(seconds: 5), startingAt: start)
        await recorder.stop()
        if busy { try writer.database.execute("COMMIT") }

        let ranges = lost.withLock { $0 }
        let gone = save == .noteFails || save == .cannotOpenStorage
        #expect(ranges.count == (gone ? 1 : 0))
        #expect(ranges.allSatisfy { $0.overlaps(start...(start + 5)) })
        let folderNotes = PendingMediaRows.count(in: MediaFolder(dataDirectory: base.dataDirectory))
        #expect(folderNotes == (save == .keptForLater ? 1 : 0))
    }

    private static func setWritable(_ writable: Bool, under folder: URL) {
        let inside = FileManager.default.enumerator(atPath: folder.path)?.allObjects ?? []
        let paths = inside.compactMap { $0 as? String }.map { folder.appendingPathComponent($0) }
        for url in [folder] + paths where url.hasDirectoryPath || url.pathExtension.isEmpty {
            try? FileManager.default.setAttributes(
                [.posixPermissions: writable ? 0o700 : 0o500],
                ofItemAtPath: url.path
            )
        }
    }

    @Test(arguments: [false, true])
    func soundLeftOutWhileAPreviewPlaysIsReportedToTheInput(playing: Bool) async throws {
        let context = try makeTestContext()
        defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
        let input = CountingInput()
        let previews = PreviewAudioGate(clock: { .now - .seconds(5) })
        let playback = playing ? previews.start { true } : nil
        let queue = ChunkQueue(handler: CollectingHandler())
        let recorder = StreamRecorder(
            input: input,
            saver: AudioSegmentSaver(
                database: context.database,
                mediaFiles: context.mediaFiles,
                workFolder: context.dataDirectory.appendingPathComponent("work")
            ),
            chunker: AudioChunker(stream: .system, detector: ThresholdDetector()),
            timing: .fast,
            previews: previews,
            isAway: { false }
        )
        await recorder.turnOn(sendingTo: queue)
        await recorder.turnOff(keepingOpenChunk: true)
        queue.finish()
        await queue.waitUntilDone()
        #expect(input.missedSamples.withLock { $0 } == (playing ? input.samples.count : 0))
        withExtendedLifetime(playback) {}
    }

    @Test func onlyAudibleSoundCountsAsMissed() {
        let heard = ContinuousClock.now
        func held(_ samples: [Float]) -> HeldSystemAudio {
            var held = HeldSystemAudio(keptFrom: heard)
            _ = held.hold(AudioSamples(samples: samples, startedAt: Date(), heardAt: heard))
            return held
        }
        var loud = held(TestAudio.syllables(seconds: 1))
        #expect(!loud.missedSound)
        _ = loud.release(surveyedAt: heard + .seconds(2))
        #expect(!loud.missedSound)
        var dropped = held(TestAudio.syllables(seconds: 1))
        _ = dropped.dropAll()
        #expect(dropped.missedSound)
        var suspect = held(TestAudio.syllables(seconds: 1))
        _ = suspect.release(surveyedAt: heard + .seconds(2), suspectFrom: heard)
        #expect(suspect.missedSound)
        var early = held(TestAudio.syllables(seconds: 1))
        _ = early.drop(heardBefore: heard + .seconds(1))
        #expect(early.missedSound)
        var quiet = held(TestAudio.silence(seconds: 5))
        _ = quiet.dropAll()
        #expect(!quiet.missedSound)
        var click = held(TestAudio.syllables(seconds: 0.1))
        _ = click.dropAll()
        #expect(!click.missedSound)
    }
}
