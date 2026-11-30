import Foundation

@testable import RecallAudio

/// An input the test drives by hand: `push` hands over samples as if a
/// device had played them, and `interrupt` acts like a device change.
final class FakeAudioInput: AudioInput, @unchecked Sendable {
    private let lock = NSLock()
    private var onSamples: (@Sendable (AudioSamples) -> Void)?
    private var onStop: (@Sendable (String) -> Void)?
    private var granted: AudioPermission
    private var failuresLeft: Int
    private(set) var startCount = 0
    private(set) var permissionChecks = 0

    init(permission: AudioPermission = .granted, failingStarts: Int = 0) {
        granted = permission
        failuresLeft = failingStarts
    }

    var isRunning: Bool { lock.withLock { onSamples != nil } }

    func permission() -> AudioPermission {
        lock.withLock {
            permissionChecks += 1
            return granted
        }
    }

    func start(
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        try lock.withLock {
            startCount += 1
            if failuresLeft > 0 {
                failuresLeft -= 1
                throw CocoaError(.fileLocking)
            }
            self.onSamples = onSamples
            self.onStop = onStop
        }
    }

    func stop() async {
        lock.withLock {
            onSamples = nil
            onStop = nil
        }
    }

    /// Hands over `samples` in 0.1 second pieces, like a real device.
    func push(_ samples: [Float], startingAt start: Date) {
        guard let onSamples = lock.withLock({ self.onSamples }) else { return }
        let piece = AudioChunk.transcriptionSampleRate / 10
        for offset in stride(from: 0, to: samples.count, by: piece) {
            let end = min(offset + piece, samples.count)
            let date = start.addingTimeInterval(Double(offset) / TestAudio.rate)
            onSamples(AudioSamples(samples: Array(samples[offset..<end]), startedAt: date))
        }
    }

    /// Acts like headphones being plugged in: the input stops by itself.
    func interrupt() {
        let onStop = lock.withLock {
            defer {
                self.onSamples = nil
                self.onStop = nil
            }
            return self.onStop
        }
        onStop?("the audio device changed")
    }
}

/// A chunk handler that only remembers what it got.
final class CollectingHandler: AudioChunkHandler, @unchecked Sendable {
    private let lock = NSLock()
    private var collected: [AudioChunk] = []
    private var log: [String] = []

    var chunks: [AudioChunk] { lock.withLock { collected } }
    /// "chunk", "finish" and "discard", in the order they arrived.
    var events: [String] { lock.withLock { log } }

    func handle(_ chunk: AudioChunk) async throws {
        lock.withLock {
            collected.append(chunk)
            log.append("chunk")
        }
    }

    func finishStretches() async {
        lock.withLock { log.append("finish") }
    }

    func discardBuffered() async {
        lock.withLock { log.append("discard") }
    }
}

/// A chunk handler that holds on to the first chunk until `release()`,
/// like a slow transcription model, so later chunks wait in the queue.
final class SlowHandler: AudioChunkHandler, @unchecked Sendable {
    private let lock = NSLock()
    private var collected: [AudioChunk] = []
    private var released = false

    var chunks: [AudioChunk] { lock.withLock { collected } }

    func release() {
        lock.withLock { released = true }
    }

    func handle(_ chunk: AudioChunk) async throws {
        lock.withLock { collected.append(chunk) }
        while !lock.withLock({ released }) {
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

/// Waits up to `seconds` for `condition` to become true.
func eventually(
    within seconds: Double = 60,
    _ condition: @Sendable () async -> Bool
) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return await condition()
}
