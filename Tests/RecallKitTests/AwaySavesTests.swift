import CoreVideo
import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallAudio
@testable import RecallScreen

/// A frame source the test drives by hand.
private actor HandFrameSource: FrameSource {
    private var onFrame: (@Sendable (ScreenFrame) -> Void)?

    func start(
        settings: FrameSourceSettings,
        onFrame: @escaping @Sendable (ScreenFrame) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        self.onFrame = onFrame
    }

    func stop() async { onFrame = nil }

    func send(_ frame: ScreenFrame) { onFrame?(frame) }
}

/// An encoder that encodes nothing, so the test needs no video hardware.
private final class EmptyEncoder: VideoSegmentEncoder, @unchecked Sendable {
    let width: Int
    let height: Int

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    func append(_ pixelBuffer: CVPixelBuffer, at offset: TimeInterval) async throws -> Bool { true }
    func finish(at offset: TimeInterval) async throws -> Data { Data("movie".utf8) }
    func cancel() {}
}

/// A microphone the test feeds by hand.
private final class HandMicrophone: AudioInput, @unchecked Sendable {
    private let lock = NSLock()
    private var onSamples: (@Sendable (AudioSamples) -> Void)?

    func permission() -> AudioPermission { .granted }

    func start(
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        lock.withLock { self.onSamples = onSamples }
    }

    func stop() async { lock.withLock { onSamples = nil } }

    /// A tone loud enough to count as sound, so the chunk is not skipped.
    func playTone(seconds: Double, startingAt start: Date) {
        let samples = (0..<Int(seconds * 16_000)).map { Float(sin(Double($0) * 0.2) * 0.3) }
        let deliver = lock.withLock { onSamples }
        deliver?(AudioSamples(samples: samples, startedAt: start))
    }
}

/// Takes chunks and does nothing, so no speech model ever loads.
private struct IgnoringHandler: AudioChunkHandler {
    func handle(_ chunk: AudioChunk) async throws {}
}

private func makeContext() throws -> CaptureContext {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-away-tests-\(UUID().uuidString)")
    let key = DatabaseKey.random()
    return CaptureContext(
        config: RecallConfig(dataDirectory: folder),
        hardware: .heavy,
        database: try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore()),
        mediaFiles: LazyMediaFiles { try EncryptedFileStore(dataDirectory: folder, key: key) }
    )
}

private func waitFor(_ condition: () async -> Bool) async throws {
    for _ in 0..<250 where !(await condition()) {
        try await Task.sleep(for: .milliseconds(20))
    }
}

/// Locking the screen stops the visual record and saves the open segment.
@Test func lockingTheScreenSavesTheOpenVideoSegment() async throws {
    let context = try makeContext()
    let source = HandFrameSource()
    let recorder = FrameRecorder(
        context: context,
        source: source,
        frontWindow: NoFrontWindowCheck(),
        segmentDuration: 300,
        now: { Date() },
        makeEncoder: { width, height in EmptyEncoder(width: width, height: height) }
    )
    let gate = AwayGate()
    let wrapped = AwayAwareSource(wrapping: recorder, gate: gate)
    try await wrapped.start()
    let buffer = try #require(PixelBuffers.make(width: 64, height: 64) { _ in })
    await source.send(ScreenFrame(pixelBuffer: buffer, capturedAt: Date(), displayID: 1))
    try await waitFor { await recorder.frameCounts().kept == 1 }

    gate.set(.screenLocked, active: true)
    await wrapped.apply(RecordingState())

    let saved = try context.database.video.segments(from: .distantPast, to: .distantFuture)
    #expect(saved.count == 1)
    #expect(await wrapped.statusLine() == "paused while away")
    await wrapped.stop()
}

/// Locking the screen stops the microphone and saves the open chunk.
@Test func lockingTheScreenSavesTheOpenAudioChunk() async throws {
    let context = try makeContext()
    let mic = HandMicrophone()
    let recorder = AudioRecorder(
        context: context,
        chunkHandler: IgnoringHandler(),
        inputs: [.mic: mic],
        options: AudioRecorderOptions(streams: [.mic]),
        workFolder: context.dataDirectory.appendingPathComponent("work"),
        watchesSleep: false
    )
    let gate = AwayGate()
    let wrapped = AwayAwareSource(wrapping: recorder, gate: gate)
    try await wrapped.start()
    mic.playTone(seconds: 5, startingAt: Date().addingTimeInterval(-5))
    try await waitFor { await recorder.isHoldingAudio() }

    gate.set(.screenLocked, active: true)
    await wrapped.apply(RecordingState())

    let saved = try context.database.audioSegments.segments(from: .distantPast, to: .distantFuture)
    #expect(saved.count == 1)
    #expect(await !recorder.isHoldingAudio())
    await wrapped.stop()
}
