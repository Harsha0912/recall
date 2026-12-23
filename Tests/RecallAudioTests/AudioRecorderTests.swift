import AVFoundation
import Foundation
import RecallCore
import RecallProcessTestSupport
import RecallStorage
import Testing
import os

@testable import RecallAudio

private struct Rig {
    let context: CaptureContext
    let mic: FakeAudioInput
    let system = FakeAudioInput()
    let handler = CollectingHandler()
    let workFolder: URL
    let recorder: AudioRecorder

    init(
        mic: FakeAudioInput = FakeAudioInput(),
        timing: RetryTiming = .fast,
        options: AudioRecorderOptions = AudioRecorderOptions(),
        isMicrophoneOff: @escaping @Sendable () -> Bool = { false }
    ) throws {
        self.mic = mic
        context = try makeTestContext()
        workFolder = context.dataDirectory.appendingPathComponent("work")
        recorder = AudioRecorder(
            context: context,
            chunkHandler: handler,
            inputs: [.mic: mic, .system: system],
            options: options,
            timing: timing,
            workFolder: workFolder,
            watchesSleep: false,
            isMicrophoneOff: isMicrophoneOff
        )
    }

    var segments: [AudioSegment] {
        (try? context.database.audioSegments.segments(from: .distantPast, to: .distantFuture))
            ?? []
    }
}

extension RetryTiming {
    static let fast = RetryTiming(
        afterInterruption: 0.05,
        afterFailure: 0.05,
        longest: 0.2,
        permissionCheck: 0.1
    )
}

@Test func aChunkIsSavedEncryptedWithARowAndHandedOver() async throws {
    let rig = try Rig()
    defer { try? FileManager.default.removeItem(at: rig.context.dataDirectory) }
    try await rig.recorder.start()

    rig.mic.push(TestAudio.syllables(seconds: 31), startingAt: Date())

    try await waitUntil("one clip in the handler") { rig.handler.chunks.count == 1 }
    let chunk = try #require(rig.handler.chunks.first)
    let segment = try #require(rig.segments.first)
    #expect(chunk.audioSegmentID == segment.id)
    #expect(segment.stream == .mic)
    #expect(rig.recorder.lastSavedMicrophoneEnd == chunk.endedAt)
    await rig.recorder.discardBuffered()
    #expect(rig.recorder.lastSavedMicrophoneEnd == nil)
    await rig.recorder.stop()
    #expect(abs(segment.endedAt.timeIntervalSince(segment.startedAt) - 30) < 0.1)
    #expect(segment.file.hasPrefix("media/audio/") && segment.file.hasSuffix(".m4a.enc"))

    let store = try rig.context.mediaFiles.store()
    let encryptedURL = try store.folder.url(for: segment.file)
    #expect((try? AVAudioFile(forReading: encryptedURL)) == nil)
    #expect(segment.bytes == (try Data(contentsOf: encryptedURL)).count)
    let reader = EncryptedAudioReader(mediaFiles: rig.context.mediaFiles)
    let decoded = try reader.samples(of: segment)
    #expect(decoded.count == chunk.samples.count)
    #expect(decoded.suffix(8_000).contains { abs($0) > 0.1 })
    #expect(!FileManager.default.fileExists(atPath: store.playbackFolder.path))
}

@Test func noPlainAudioIsLeftOnDisk() async throws {
    let rig = try Rig()
    defer { try? FileManager.default.removeItem(at: rig.context.dataDirectory) }
    try await rig.recorder.start()

    rig.mic.push(TestAudio.syllables(seconds: 65), startingAt: Date())
    try await waitUntil("two saved clips") { rig.segments.count == 2 }
    #expect(!FileManager.default.fileExists(atPath: rig.workFolder.path))
    await rig.recorder.stop()

    #expect(!FileManager.default.fileExists(atPath: rig.workFolder.path))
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

@Test func systemOnlyRecorderNeverStartsMicAndRespectsCallModeAndPause() async throws {
    let rig = try Rig(options: AudioRecorderOptions(streams: [.system]))
    await rig.recorder.apply(RecordingState(paused: true, callMode: true))
    try await rig.recorder.start()
    #expect(rig.system.startCount == 0)
    await rig.recorder.apply(RecordingState(callMode: false))
    #expect(rig.system.startCount == 0)
    await rig.recorder.apply(RecordingState(callMode: true))
    #expect(rig.system.isRunning)
    await rig.recorder.apply(RecordingState(paused: true, callMode: true))
    #expect(!rig.system.isRunning)
    await rig.recorder.apply(RecordingState(callMode: true))
    #expect(rig.system.isRunning)
    await rig.recorder.apply(RecordingState(callMode: false))
    #expect(!rig.system.isRunning)
    await rig.recorder.stop()
    #expect(rig.mic.permissionChecks == 0)
    #expect(rig.mic.startCount == 0)
}

@Test func systemAudioRecordsOnlyInCallMode() async throws {
    let rig = try Rig()
    try await rig.recorder.start()

    #expect(rig.mic.isRunning)
    #expect(!rig.system.isRunning)

    await rig.recorder.apply(RecordingState(callMode: true))
    #expect(rig.system.isRunning)
    rig.system.push(TestAudio.syllables(seconds: 5), startingAt: Date())

    await rig.recorder.apply(RecordingState(callMode: false))
    #expect(!rig.system.isRunning)
    #expect(rig.mic.isRunning)
    try await waitUntil("one saved system clip") { rig.segments.map(\.stream) == [.system] }
    await rig.recorder.stop()
}

@Test func pauseStopsBothStreamsAndDropsTheOpenChunks() async throws {
    let rig = try Rig()
    try await rig.recorder.start()
    await rig.recorder.apply(RecordingState(callMode: true))
    rig.mic.push(TestAudio.syllables(seconds: 10), startingAt: Date())
    rig.system.push(TestAudio.syllables(seconds: 10), startingAt: Date())
    try await waitUntil("the recorder to hold sound") { await rig.recorder.isHoldingAudio() }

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
    rig.mic.push(TestAudio.syllables(seconds: 12), startingAt: Date() - 12)
    try await waitUntil("the recorder to hold sound") { await rig.recorder.isHoldingAudio() }

    await rig.recorder.discardBuffered()

    #expect(await !rig.recorder.isHoldingAudio())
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

    mic.push(TestAudio.syllables(seconds: 61), startingAt: Date() - 61)
    try await waitUntil("one clip in the handler") { handler.chunks.count == 1 }
    try await waitUntil("the microphone to record with two saved clips") {
        await recorder.statusLine() == "mic recording, 2 clips saved"
    }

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

    let chunk = try #require(rig.handler.chunks.first)
    #expect(rig.handler.chunks.count == 1)
    #expect(abs(chunk.duration - 10) < 0.1)
}

@Test func stoppingFinishesStretchesAfterTheLastChunk() async throws {
    let rig = try Rig()
    try await rig.recorder.start()
    rig.mic.push(TestAudio.syllables(seconds: 4), startingAt: Date())
    try await waitUntil("the recorder to hold sound") { await rig.recorder.isHoldingAudio() }

    await rig.recorder.stop()

    #expect(rig.handler.events == ["chunk", "finish"])
}

@Test func callModeOffAndPauseFinishStretches() async throws {
    let rig = try Rig()
    await rig.recorder.apply(RecordingState(callMode: true))
    try await rig.recorder.start()
    #expect(rig.system.isRunning)

    await rig.recorder.apply(RecordingState(callMode: false))
    try await waitUntil("one finished stretch") { rig.handler.events == ["finish"] }

    await rig.recorder.apply(RecordingState(paused: true))
    try await waitUntil("two finished stretches") { rig.handler.events == ["finish", "finish"] }
    await rig.recorder.stop()
    #expect(rig.handler.events == ["finish", "finish"])
}

@Test func discardingReachesTheChunkHandler() async throws {
    let rig = try Rig()
    try await rig.recorder.start()
    await rig.recorder.discardBuffered()
    #expect(rig.handler.events == ["discard"])
    await rig.recorder.stop()
}

private func state(microphone: Bool, paused: Bool = false, callMode: Bool = false)
    -> RecordingState
{
    var state = RecordingState(paused: paused, callMode: callMode)
    state.microphoneEnabled = microphone
    return state
}

@Test func aMicrophoneTurnedOffNeverStarts() async throws {
    let rig = try Rig()
    await rig.recorder.apply(state(microphone: false))
    try await rig.recorder.start()
    #expect(rig.mic.startCount == 0)
    await rig.recorder.apply(state(microphone: false, paused: true))
    await rig.recorder.apply(state(microphone: false))
    #expect(rig.mic.startCount == 0 && rig.mic.permissionChecks == 0)
    #expect(await rig.recorder.statusLine() == "mic off, system off, 0 clips saved")
    await rig.recorder.apply(state(microphone: true))
    #expect(rig.mic.isRunning)
    await rig.recorder.stop()
}

@Test func turningTheMicrophoneOffKeepsTheSentenceSoFarAndNothingAfter() async throws {
    let rig = try Rig()
    try await rig.recorder.start()
    let began = Date()
    rig.mic.push(TestAudio.syllables(seconds: 5), startingAt: began)
    try await waitUntil("the recorder to hold sound") { await rig.recorder.isHoldingAudio() }

    await rig.recorder.apply(state(microphone: false))
    #expect(!rig.mic.isRunning)
    rig.mic.push(TestAudio.syllables(seconds: 20), startingAt: began.addingTimeInterval(5))

    try await waitUntil("one saved clip") { rig.segments.count == 1 }
    #expect(await !rig.recorder.isHoldingAudio())
    await rig.recorder.stop()
    let saved = try #require(rig.segments.first)
    #expect(rig.segments.count == 1 && saved.stream == .mic)
    #expect(saved.endedAt <= began.addingTimeInterval(5.2))
}

@Test func theMicrophoneSwitchLeavesACallsOtherSideAlone() async throws {
    let rig = try Rig()
    await rig.recorder.apply(state(microphone: true, callMode: true))
    try await rig.recorder.start()
    let starts = rig.system.startCount
    #expect(rig.mic.isRunning && rig.system.isRunning)

    await rig.recorder.apply(state(microphone: false, callMode: true))
    #expect(!rig.mic.isRunning && rig.system.isRunning)
    await rig.recorder.apply(state(microphone: true, callMode: true))
    #expect(rig.mic.isRunning && rig.system.isRunning && rig.system.startCount == starts)
    await rig.recorder.stop()
}

@Test func pauseStillDropsTheSentenceWhenTheMicrophoneIsTurnedOffToo() async throws {
    let rig = try Rig()
    try await rig.recorder.start()
    rig.mic.push(TestAudio.syllables(seconds: 5), startingAt: Date())
    try await waitUntil("the recorder to hold sound") { await rig.recorder.isHoldingAudio() }
    await rig.recorder.apply(state(microphone: false, paused: true))
    await rig.recorder.stop()
    #expect(rig.segments.isEmpty)
}

@Test func nothingSaidAfterTheClickIsKeptWhileTheMicrophoneIsSlowToStop() async throws {
    let isOff = OSAllocatedUnfairLock(initialState: false)
    let rig = try Rig(isMicrophoneOff: { isOff.withLock { $0 } })
    defer { try? FileManager.default.removeItem(at: rig.context.dataDirectory) }
    await rig.recorder.apply(state(microphone: true, callMode: true))
    try await rig.recorder.start()
    let began = Date()
    rig.mic.push(TestAudio.syllables(seconds: 5), startingAt: began)
    try await waitUntil("the recorder to hold sound") { await rig.recorder.isHoldingAudio() }

    isOff.withLock { $0 = true }
    #expect(rig.mic.isRunning)
    rig.mic.push(TestAudio.syllables(seconds: 20), startingAt: began.addingTimeInterval(5))
    await rig.recorder.apply(state(microphone: false, callMode: true))
    #expect(!rig.mic.isRunning && rig.system.isRunning)
    await rig.recorder.stop()
    let saved = rig.segments.filter { $0.stream == .mic }
    #expect(saved.count == 1)
    #expect(saved.allSatisfy { $0.endedAt <= began.addingTimeInterval(5.2) })
}
