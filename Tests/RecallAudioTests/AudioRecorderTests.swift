import AVFoundation
import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallAudio

/// One recorder wired to fake inputs, with its own data and work folders.
private struct Rig {
    let context: CaptureContext
    let mic: FakeAudioInput
    let system = FakeAudioInput()
    let handler = CollectingHandler()
    let workFolder: URL
    let recorder: AudioRecorder

    init(mic: FakeAudioInput = FakeAudioInput(), timing: RetryTiming = .fast) throws {
        self.mic = mic
        context = try makeTestContext()
        workFolder = context.dataDirectory.appendingPathComponent("work")
        recorder = AudioRecorder(
            context: context,
            chunkHandler: handler,
            inputs: [.mic: mic, .system: system],
            options: AudioRecorderOptions(),
            timing: timing,
            workFolder: workFolder,
            watchesSleep: false
        )
    }

    var segments: [AudioSegment] {
        (try? context.database.audioSegments.segments(from: .distantPast, to: .distantFuture))
            ?? []
    }
}

extension RetryTiming {
    /// Waits short enough for tests.
    static let fast = RetryTiming(
        afterInterruption: 0.05,
        afterFailure: 0.05,
        longest: 0.2,
        permissionCheck: 0.1
    )
}

@Test func aChunkIsSavedEncryptedWithARowAndHandedOver() async throws {
    let rig = try Rig()
    try await rig.recorder.start()

    rig.mic.push(TestAudio.syllables(seconds: 31), startingAt: Date())

    #expect(await eventually { rig.handler.chunks.count == 1 })
    let chunk = try #require(rig.handler.chunks.first)
    let segment = try #require(rig.segments.first)
    #expect(chunk.audioSegmentID == segment.id)
    #expect(segment.stream == .mic)
    #expect(abs(segment.endedAt.timeIntervalSince(segment.startedAt) - 30) < 0.1)
    #expect(segment.file.hasPrefix("media/audio/") && segment.file.hasSuffix(".m4a.enc"))

    // The file on disk is not readable audio; decrypted, it is a 30 s m4a.
    let store = try rig.context.mediaFiles.store()
    let encryptedURL = try store.folder.url(for: segment.file)
    #expect((try? AVAudioFile(forReading: encryptedURL)) == nil)
    #expect(segment.bytes == (try Data(contentsOf: encryptedURL)).count)
    let plainURL = try store.decryptToTemporaryFile(segment.file)
    defer { try? FileManager.default.removeItem(at: plainURL) }
    let decoded = try AVAudioFile(forReading: plainURL)
    #expect(abs(Double(decoded.length) / 16_000 - 30) < 0.2)
    await rig.recorder.stop()
}

@Test func noPlainAudioIsLeftOnDisk() async throws {
    let rig = try Rig()
    try await rig.recorder.start()

    rig.mic.push(TestAudio.syllables(seconds: 65), startingAt: Date())
    #expect(await eventually { rig.segments.count == 2 })
    await rig.recorder.stop()

    let leftovers = try FileManager.default.contentsOfDirectory(atPath: rig.workFolder.path)
    #expect(leftovers.isEmpty)
    let attributes = try FileManager.default.attributesOfItem(atPath: rig.workFolder.path)
    #expect(attributes[.posixPermissions] as? Int == 0o700)
    // Nothing under the data folder is a plain .m4a.
    let enumerator = FileManager.default.enumerator(atPath: rig.context.dataDirectory.path)
    let files = enumerator?.compactMap { $0 as? String } ?? []
    #expect(!files.contains { $0.hasSuffix(".m4a") })
}

@Test func leftoverPlainFilesFromACrashAreRemovedAtStart() async throws {
    let rig = try Rig()
    try FileManager.default.createDirectory(at: rig.workFolder, withIntermediateDirectories: true)
    let leftover = rig.workFolder.appendingPathComponent("crash.m4a")
    try Data([1, 2, 3]).write(to: leftover)

    try await rig.recorder.start()
    await rig.recorder.stop()

    #expect(!FileManager.default.fileExists(atPath: leftover.path))
}

@Test func eachDataFolderGetsItsOwnWorkFolder() {
    let one = AudioSegmentSaver.defaultWorkFolder(for: URL(fileURLWithPath: "/tmp/a"))
    let two = AudioSegmentSaver.defaultWorkFolder(for: URL(fileURLWithPath: "/tmp/b"))

    #expect(one != two)
    #expect(one == AudioSegmentSaver.defaultWorkFolder(for: URL(fileURLWithPath: "/tmp/a")))
    #expect(one.deletingLastPathComponent().lastPathComponent == "recall-audio")
}

@Test func systemAudioRecordsOnlyInCallMode() async throws {
    let rig = try Rig()
    try await rig.recorder.start()

    #expect(rig.mic.isRunning)
    #expect(!rig.system.isRunning)

    await rig.recorder.apply(RecordingState(callMode: true))
    #expect(rig.system.isRunning)
    rig.system.push(TestAudio.syllables(seconds: 5), startingAt: Date())

    // Turning call mode off saves the open system chunk and stops the stream.
    await rig.recorder.apply(RecordingState(callMode: false))
    #expect(!rig.system.isRunning)
    #expect(rig.mic.isRunning)
    #expect(await eventually { rig.segments.map(\.stream) == [.system] })
    await rig.recorder.stop()
}

@Test func pauseStopsBothStreamsAndDropsTheOpenChunks() async throws {
    let rig = try Rig()
    try await rig.recorder.start()
    await rig.recorder.apply(RecordingState(callMode: true))
    rig.mic.push(TestAudio.syllables(seconds: 10), startingAt: Date())
    rig.system.push(TestAudio.syllables(seconds: 10), startingAt: Date())
    #expect(await eventually { await rig.recorder.isHoldingAudio() })

    await rig.recorder.apply(RecordingState(paused: true, callMode: true))

    #expect(!rig.mic.isRunning)
    #expect(!rig.system.isRunning)
    #expect(await !rig.recorder.isHoldingAudio())
    await rig.recorder.stop()
    #expect(rig.segments.isEmpty)
    #expect(rig.handler.chunks.isEmpty)
    #expect(await rig.recorder.statusLine() == "mic off, system off, 0 clips saved")
}

@Test func discardingBufferedAudioLeavesNothingInMemory() async throws {
    let rig = try Rig()
    try await rig.recorder.start()
    // Stamped in the past, like a real device, so pieces still on their way
    // when the discard happens are recognised as old and skipped.
    rig.mic.push(TestAudio.syllables(seconds: 12), startingAt: Date() - 12)
    #expect(await eventually { await rig.recorder.isHoldingAudio() })

    await rig.recorder.discardBuffered()

    #expect(await !rig.recorder.isHoldingAudio())
    // Still recording: new audio makes a new chunk, without the old audio.
    #expect(rig.mic.isRunning)
    rig.mic.push(TestAudio.syllables(seconds: 4), startingAt: Date())
    await rig.recorder.stop()
    let segment = try #require(rig.segments.first)
    #expect(rig.segments.count == 1)
    #expect(abs(segment.endedAt.timeIntervalSince(segment.startedAt) - 4) < 0.1)
}

@Test func discardingAlsoDropsChunksWaitingForTheHandler() async throws {
    let context = try makeTestContext()
    let mic = FakeAudioInput()
    let handler = SlowHandler()
    let recorder = AudioRecorder(
        context: context,
        chunkHandler: handler,
        inputs: [.mic: mic],
        options: AudioRecorderOptions(streams: [.mic]),
        timing: .fast,
        workFolder: context.dataDirectory.appendingPathComponent("work"),
        watchesSleep: false
    )
    try await recorder.start()

    // Two 30 s chunks: the handler holds the first, the second waits.
    mic.push(TestAudio.syllables(seconds: 61), startingAt: Date() - 61)
    #expect(await eventually { handler.chunks.count == 1 })
    #expect(await eventually { await recorder.statusLine() == "mic recording, 2 clips saved" })

    await recorder.discardBuffered()
    handler.release()
    await recorder.stop()
    await recorder.waitForChunkHandler()

    #expect(handler.chunks.count == 1)
}

@Test func quittingSavesTheOpenChunk() async throws {
    let rig = try Rig()
    try await rig.recorder.start()
    rig.mic.push(TestAudio.syllables(seconds: 7), startingAt: Date())

    await rig.recorder.stop()
    await rig.recorder.waitForChunkHandler()

    #expect(rig.segments.count == 1)
    #expect(rig.handler.chunks.count == 1)
}

@Test func silenceIsNotSaved() async throws {
    let rig = try Rig()
    try await rig.recorder.start()

    rig.mic.push(TestAudio.silence(seconds: 65), startingAt: Date())
    await rig.recorder.stop()
    await rig.recorder.waitForChunkHandler()

    #expect(rig.segments.isEmpty)
    #expect(rig.handler.chunks.isEmpty)
}

@Test func aWAVFileRecordsLikeAMicrophone() async throws {
    let rig = try Rig()
    let url = rig.context.dataDirectory.appendingPathComponent("fixture.wav")
    try writeWAVFixture(to: url)
    try await rig.recorder.start()

    rig.mic.push(try readResampled(url), startingAt: Date())
    await rig.recorder.stop()
    await rig.recorder.waitForChunkHandler()

    // 10 s of audio with speech in it is one chunk, kept whole.
    let chunk = try #require(rig.handler.chunks.first)
    #expect(rig.handler.chunks.count == 1)
    #expect(abs(chunk.duration - 10) < 0.1)
}

@Test func stoppingFinishesStretchesAfterTheLastChunk() async throws {
    let rig = try Rig()
    try await rig.recorder.start()
    rig.mic.push(TestAudio.syllables(seconds: 4), startingAt: Date())
    #expect(await eventually { await rig.recorder.isHoldingAudio() })

    await rig.recorder.stop()

    #expect(rig.handler.events == ["chunk", "finish"])
}

@Test func callModeOffAndPauseFinishStretches() async throws {
    let rig = try Rig()
    await rig.recorder.apply(RecordingState(callMode: true))
    try await rig.recorder.start()
    #expect(rig.system.isRunning)

    await rig.recorder.apply(RecordingState(callMode: false))
    #expect(await eventually { rig.handler.events == ["finish"] })

    await rig.recorder.apply(RecordingState(paused: true))
    #expect(await eventually { rig.handler.events == ["finish", "finish"] })
    await rig.recorder.stop()
    // Nothing was on after the pause, so stopping asks for nothing more.
    #expect(rig.handler.events == ["finish", "finish"])
}

@Test func discardingReachesTheChunkHandler() async throws {
    let rig = try Rig()
    try await rig.recorder.start()
    await rig.recorder.discardBuffered()
    #expect(rig.handler.events == ["discard"])
    await rig.recorder.stop()
}
