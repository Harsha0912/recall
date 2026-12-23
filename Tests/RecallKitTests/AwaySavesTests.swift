import CoreVideo
import Foundation
import RecallCore
import RecallKit
import RecallProcessTestSupport
import RecallStorage
import Testing

@testable import RecallAudio
@testable import RecallScreen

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

private final class HandMicrophone: AudioInput, @unchecked Sendable {
    private let lock = NSLock()
    private var onSamples: (@Sendable (AudioSamples) -> Void)?
    private var stopHangs = false
    private var stopEntered = false
    private var heldStop: CheckedContinuation<Void, Never>?

    var isStopping: Bool { lock.withLock { stopEntered } }

    func hangNextStop() { lock.withLock { stopHangs = true } }

    func releaseStop() {
        let held = lock.withLock {
            defer { heldStop = nil }
            return heldStop
        }
        held?.resume()
    }

    func permission() -> AudioPermission { .granted }

    func start(
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        lock.withLock { self.onSamples = onSamples }
    }

    func stop() async {
        let hangs = lock.withLock {
            defer { stopHangs = false }
            return stopHangs
        }
        if hangs {
            await withCheckedContinuation { continuation in
                lock.withLock {
                    heldStop = continuation
                    stopEntered = true
                }
            }
        }
        lock.withLock { onSamples = nil }
    }

    func playTone(seconds: Double, startingAt start: Date) {
        let samples = (0..<Int(seconds * 16_000)).map { index in
            index < 16_000 ? 0 : Float(sin(Double(index) * 0.2) * 0.3)
        }
        let deliver = lock.withLock { onSamples }
        let heard = ContinuousClock.now + .seconds(start.timeIntervalSinceNow)
        deliver?(AudioSamples(samples: samples, startedAt: start, heardAt: heard))
    }
}

private struct IgnoringHandler: AudioChunkHandler {
    func handle(_ chunk: AudioChunk) async throws {}
}

private final class CountingHandler: AudioChunkHandler, @unchecked Sendable {
    private let lock = NSLock()
    private var handled = 0

    var count: Int { lock.withLock { handled } }

    func handle(_ chunk: AudioChunk) async throws {
        lock.withLock { handled += 1 }
    }
}

private func makeAudioRecorder(
    context: CaptureContext,
    mic: HandMicrophone,
    handler: any AudioChunkHandler,
    gate: AwayGate
) -> AudioRecorder {
    AudioRecorder(
        context: context,
        chunkHandler: handler,
        inputs: [.mic: mic],
        options: AudioRecorderOptions(streams: [.mic]),
        workFolder: context.dataDirectory.appendingPathComponent("work"),
        watchesSleep: false,
        isAway: gate.audioCheck
    )
}

private func makeContext() throws -> CaptureContext {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-away-tests-\(UUID().uuidString)")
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
    try await waitUntil { await recorder.frameCounts().kept == 1 }

    gate.set(.screenLocked, active: true)
    await wrapped.apply(RecordingState())

    let saved = try context.database.video.segments(from: .distantPast, to: .distantFuture)
    #expect(saved.count == 1)
    #expect(await wrapped.statusLine() == "paused while away")
    await wrapped.stop()
}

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
    try await waitUntil { await recorder.isHoldingAudio() }

    gate.set(.screenLocked, active: true)
    await wrapped.apply(RecordingState())

    let saved = try context.database.audioSegments.segments(from: .distantPast, to: .distantFuture)
    #expect(saved.count == 1)
    #expect(await !recorder.isHoldingAudio())
    await wrapped.stop()
}

@Test func audioThatArrivesWhileLockedIsNotSavedOrTranscribedWhenTheStopHangs() async throws {
    let context = try makeContext()
    let mic = HandMicrophone()
    let handler = CountingHandler()
    let gate = AwayGate()
    let recorder = makeAudioRecorder(context: context, mic: mic, handler: handler, gate: gate)
    let wrapped = AwayAwareSource(wrapping: recorder, gate: gate)
    try await wrapped.start()

    mic.hangNextStop()
    gate.set(.screenLocked, active: true)
    let locking = Task { await wrapped.apply(RecordingState()) }
    try await waitUntil { mic.isStopping }
    mic.playTone(seconds: 40, startingAt: Date())

    gate.set(.screenLocked, active: false)
    mic.playTone(seconds: 5, startingAt: Date())
    try await waitUntil { await recorder.isHoldingAudio() }

    let saved = try context.database.audioSegments.segments(from: .distantPast, to: .distantFuture)
    #expect(saved.isEmpty)
    #expect(handler.count == 0)
    mic.releaseStop()
    await locking.value
    await wrapped.stop()
}

@Test func aPauseReachesARecorderWhoseStopHangsAndNothingMoreIsSaved() async throws {
    let context = try makeContext()
    let mic = HandMicrophone()
    let handler = CountingHandler()
    let recorder = makeAudioRecorder(
        context: context,
        mic: mic,
        handler: handler,
        gate: AwayGate()
    )
    let live = LiveSources(sources: [recorder], stopWait: { _ in })
    try await recorder.start()
    mic.playTone(seconds: 5, startingAt: Date())
    try await waitUntil { await recorder.isHoldingAudio() }

    mic.hangNextStop()
    await live.stop()
    #expect(await live.report().stillStopping == [recorder.name])

    let discards = recorder.saveGate.discardRequests
    await live.apply(RecordingState(paused: true))
    try await waitUntil { recorder.saveGate.discardRequests > discards }
    mic.playTone(seconds: 40, startingAt: Date())
    mic.releaseStop()
    await live.lateStopsFinished()

    let saved = try context.database.audioSegments.segments(from: .distantPast, to: .distantFuture)
    #expect(saved.isEmpty)
    #expect(handler.count == 0)
    #expect(await !recorder.isHoldingAudio())
}

@Test func displaySleepAloneKeepsSavingAudio() async throws {
    let context = try makeContext()
    let mic = HandMicrophone()
    let gate = AwayGate()
    let recorder = makeAudioRecorder(
        context: context,
        mic: mic,
        handler: IgnoringHandler(),
        gate: gate
    )
    let wrapped = AwayAwareSource(wrapping: recorder, gate: gate)
    try await wrapped.start()

    gate.set(.displayAsleep, active: true)
    await wrapped.apply(RecordingState())
    mic.playTone(seconds: 5, startingAt: Date().addingTimeInterval(-5))
    try await waitUntil { await recorder.isHoldingAudio() }
    await wrapped.stop()

    let saved = try context.database.audioSegments.segments(from: .distantPast, to: .distantFuture)
    #expect(saved.count == 1)
}

private final class PendingTapInput: AudioInput, @unchecked Sendable {
    private let lock = NSLock()
    private var batcher: AudioSampleBatcher?
    private var sink: (@Sendable (AudioSamples) -> Void)?
    let buffered: Bool

    private let isAway: @Sendable () -> Bool

    init(buffered: Bool, isAway: @escaping @Sendable () -> Bool) {
        self.buffered = buffered
        self.isAway = isAway
    }

    func permission() -> AudioPermission { .granted }

    func start(
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        lock.withLock {
            sink = onSamples
            if buffered { batcher = AudioSampleBatcher(isAway: isAway, deliver: onSamples) }
        }
    }

    func stop() async {
        lock.withLock {
            batcher?.close()
            batcher = nil
            sink = nil
        }
    }

    func discardHeld() { lock.withLock { batcher?.discard() } }

    func push(_ piece: AudioSamples) {
        lock.withLock {
            if let batcher { batcher.add(piece) } else { sink?(piece) }
        }
    }
}

private final class PendingTapHandler: AudioChunkHandler, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Float] = []
    var samples: [Float] { lock.withLock { values } }

    func handle(_ chunk: AudioChunk) async throws {
        lock.withLock { values.append(contentsOf: chunk.samples) }
    }
}

@MainActor
@Test(
    arguments: [true, false],
    [SystemEvent.screensaverStart, .lock, .sessionResign, .displaySleep]
)
func aTapHeardBeforeReturnCannotRideTheNextBatch(buffered: Bool, event: SystemEvent) async throws {
    let rig = try LifecycleRig()
    let context = try makeContext()
    defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
    let input = PendingTapInput(buffered: buffered, isAway: rig.gate.audioCheck)
    let handler = PendingTapHandler()
    let recorder = AudioRecorder(
        context: context,
        chunkHandler: handler,
        inputs: [.mic: input],
        options: AudioRecorderOptions(streams: [.mic]),
        workFolder: context.dataDirectory.appendingPathComponent("work"),
        watchesSleep: false,
        isAway: rig.gate.audioCheck
    )
    rig.coordinator.sources = LiveSources(sources: [
        AwayAwareSource(wrapping: recorder, gate: rig.gate)
    ])
    await rig.started()
    let origin = ContinuousClock.now - .seconds(2)
    let date = Date() - 2
    func piece(_ milliseconds: Int, _ samples: [Float]) -> AudioSamples {
        AudioSamples(
            samples: samples,
            startedAt: date + Double(milliseconds) / 1000,
            heardAt: origin + .milliseconds(milliseconds)
        )
    }
    let prefix =
        Array(repeating: Float.zero, count: 480) + Array(repeating: Float(0.2), count: 18_720)
    input.push(piece(-1200, prefix))
    rig.system.send(event)
    #expect(rig.gate.stopsAudio == (event != .displaySleep))
    input.push(piece(0, Array(repeating: 0.7, count: 800)))
    switch event {
    case .lock: rig.system.send(.unlock)
    case .sessionResign: rig.system.send(.sessionActive)
    case .screensaverStart: rig.system.send(.screensaverStop)
    default: rig.system.send(.displayWake)
    }
    #expect(!rig.gate.stopsAudio)
    input.push(piece(50, Array(repeating: 0.1, count: 800)))
    await rig.coordinator.idle()
    await rig.finish()
    await recorder.waitForChunkHandler()
    #expect(handler.samples.starts(with: prefix))
    #expect(handler.samples.contains(0.7) == (event == .displaySleep))
}
