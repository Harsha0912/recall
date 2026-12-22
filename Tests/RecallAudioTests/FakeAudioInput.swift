import Foundation

@testable import RecallAudio

final class FakeAudioInput: AudioInput, @unchecked Sendable {
    private let lock = NSLock()
    private var onSamples: (@Sendable (AudioSamples) -> Void)?
    private var onStop: (@Sendable (String) -> Void)?
    private var granted: AudioPermission
    private var failuresLeft: Int
    private var stopsLeft: Int
    private let stopDelay: Duration
    private let startDelay = Duration.milliseconds(100)
    private let holdsStoppingStarts: Bool
    private let holdsStops: Bool
    private let heard: @Sendable (Date) -> ContinuousClock.Instant
    private var nothingSaved: String?
    private var ending: ContinuousClock.Instant?
    private var lastOnSamples: (@Sendable (AudioSamples) -> Void)?
    private var holding = false
    private var stillClosing = false
    private(set) var startCount = 0
    private(set) var permissionChecks = 0
    private var startWatchers: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []
    private var heldStart: CheckedContinuation<Void, Never>?
    private var startReleased = false
    private var heldStop: CheckedContinuation<Void, Never>?
    private var stopReleased = false

    init(
        permission: AudioPermission = .granted,
        failingStarts: Int = 0,
        stoppingStarts: Int = 0,
        stopDelay: Duration = .zero,
        holdingStoppingStarts: Bool = false,
        holdingStops: Bool = false,
        heard: @escaping @Sendable (Date) -> ContinuousClock.Instant = heardMatchingWallClock
    ) {
        self.heard = heard
        granted = permission
        failuresLeft = failingStarts
        stopsLeft = stoppingStarts
        self.stopDelay = stopDelay
        holdsStoppingStarts = holdingStoppingStarts
        holdsStops = holdingStops
    }

    var isRunning: Bool { lock.withLock { onSamples != nil } }

    func setSavingNothing(_ reason: String?) { lock.withLock { nothingSaved = reason } }

    func savingNothing() -> String? { lock.withLock { nothingSaved } }

    func setEnding(_ through: ContinuousClock.Instant?) { lock.withLock { ending = through } }

    func endingThrough(generation: Int) -> ContinuousClock.Instant? { lock.withLock { ending } }

    func pushLate(_ samples: [Float], startingAt start: Date) {
        lock.withLock { lastOnSamples }?(
            AudioSamples(samples: samples, startedAt: start, heardAt: heard(start))
        )
    }

    var isStillClosing: Bool { lock.withLock { stillClosing } }

    func setStillClosing(_ value: Bool) { lock.withLock { stillClosing = value } }

    func setHoldsSound(_ value: Bool) { lock.withLock { holding = value } }

    func holdsSound(before date: Date, loudness gate: Float) -> Bool { lock.withLock { holding } }

    var isHoldingStart: Bool { lock.withLock { heldStart != nil } }

    var isHoldingStop: Bool { lock.withLock { heldStop != nil } }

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
        let stopsNow = try lock.withLock {
            startCount += 1
            if failuresLeft > 0 {
                failuresLeft -= 1
                throw CocoaError(.fileLocking)
            }
            self.onSamples = onSamples
            lastOnSamples = onSamples
            self.onStop = onStop
            guard stopsLeft > 0 else { return false }
            stopsLeft -= 1
            return true
        }
        let ready = lock.withLock {
            let count = startCount
            defer { startWatchers.removeAll { $0.count <= count } }
            return startWatchers.filter { $0.count <= count }.map(\.continuation)
        }
        ready.forEach { $0.resume() }
        guard stopsNow else { return }
        onStop("the audio device changed")
        guard holdsStoppingStarts else {
            try? await Task.sleep(for: startDelay)
            return
        }
        await withCheckedContinuation { continuation in
            let released = lock.withLock {
                if startReleased { return true }
                heldStart = continuation
                return false
            }
            if released { continuation.resume() }
        }
    }

    func releaseStart() {
        let held = lock.withLock {
            startReleased = true
            defer { heldStart = nil }
            return heldStart
        }
        held?.resume()
    }

    func started(times count: Int) async {
        await withCheckedContinuation { continuation in
            let done = lock.withLock {
                if startCount >= count, onSamples != nil { return true }
                startWatchers.append((count, continuation))
                return false
            }
            if done { continuation.resume() }
        }
    }

    func releaseStop() {
        let held = lock.withLock {
            stopReleased = true
            defer { heldStop = nil }
            return heldStop
        }
        held?.resume()
    }

    func stop() async {
        if holdsStops {
            await withCheckedContinuation { continuation in
                let released = lock.withLock {
                    if stopReleased { return true }
                    heldStop = continuation
                    return false
                }
                if released { continuation.resume() }
            }
        } else {
            try? await Task.sleep(for: stopDelay)
        }
        lock.withLock {
            onSamples = nil
            onStop = nil
        }
    }

    func push(
        _ samples: [Float],
        startingAt start: Date,
        heardAt: ContinuousClock.Instant? = nil
    ) {
        guard let onSamples = lock.withLock({ self.onSamples }) else { return }
        let first = heardAt ?? heard(start)
        let piece = AudioChunk.transcriptionSampleRate / 10
        for offset in stride(from: 0, to: samples.count, by: piece) {
            let end = min(offset + piece, samples.count)
            let date = start.addingTimeInterval(Double(offset) / TestAudio.rate)
            let instant =
                first + .nanoseconds(Int64(offset) * 1_000_000_000 / Int64(TestAudio.rate))
            onSamples(
                AudioSamples(
                    samples: Array(samples[offset..<end]),
                    startedAt: date,
                    heardAt: instant
                )
            )
        }
    }

    func pushInOnePiece(_ samples: [Float], startingAt start: Date) {
        guard let onSamples = lock.withLock({ self.onSamples }) else { return }
        onSamples(
            AudioSamples(samples: samples, startedAt: start, heardAt: heard(start))
        )
    }

    func stopForGood() {
        lock.withLock { failuresLeft = .max }
        interrupt()
    }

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

final class CollectingHandler: AudioChunkHandler, @unchecked Sendable {
    private let lock = NSLock()
    private var collected: [AudioChunk] = []
    private var log: [String] = []

    var chunks: [AudioChunk] { lock.withLock { collected } }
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
