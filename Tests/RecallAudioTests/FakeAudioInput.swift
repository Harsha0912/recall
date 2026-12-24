import Foundation
import RecallProcessTestSupport
import Testing
import os

@testable import RecallAudio

final class FakeAudioInput: AudioInput, @unchecked Sendable {
    private let lock = NSLock()
    private var onSamples: (@Sendable (AudioSamples) -> Void)?
    private var onStop: (@Sendable (String) -> Void)?
    private var granted: AudioPermission
    private var failuresLeft: Int
    private var stopsLeft: Int
    private let failure: any Error
    private let startDelay = Duration.milliseconds(100)
    private let holdsStoppingStarts: Bool
    private let holdsStops: Bool
    private let heard: @Sendable (Date) -> ContinuousClock.Instant
    private let connected = OSAllocatedUnfairLock(initialState: true)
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
        failingWith failure: any Error = CocoaError(.fileLocking),
        stoppingStarts: Int = 0,
        holdingStoppingStarts: Bool = false,
        holdingStops: Bool = false,
        heard: @escaping @Sendable (Date) -> ContinuousClock.Instant = heardMatchingWallClock
    ) {
        self.heard = heard
        granted = permission
        failuresLeft = failingStarts
        self.failure = failure
        stopsLeft = stoppingStarts
        holdsStoppingStarts = holdingStoppingStarts
        holdsStops = holdingStops
    }

    var isRunning: Bool { lock.withLock { onSamples != nil } }

    var isHoldingStart: Bool { lock.withLock { heldStart != nil } }

    var isHoldingStop: Bool { lock.withLock { heldStop != nil } }

    private let lookup = OSAllocatedUnfairLock(initialState: (hangs: false, isRunning: false))

    var isLookingForDevice: Bool { lookup.withLock { $0.isRunning } }

    func hangDeviceLookup() { lookup.withLock { $0.hangs = true } }

    func finishDeviceLookup() { lookup.withLock { $0.hangs = false } }

    func hasDevice() async -> Bool {
        lookForDevice()
        return connected.withLock { $0 }
    }

    private func lookForDevice() {
        lookup.withLock { $0.isRunning = true }
        let deadline = Date().addingTimeInterval(180)
        while lookup.withLock({ $0.hangs }), Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        lookup.withLock { $0.isRunning = false }
    }

    func failStarts(_ count: Int) { lock.withLock { failuresLeft = count } }

    func allow(_ permission: AudioPermission) { lock.withLock { granted = permission } }

    func connect(_ value: Bool) { connected.withLock { $0 = value } }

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
                throw failure
            }
            self.onSamples = onSamples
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

func waitUntilOrRecord(
    _ what: String,
    file: StaticString = #fileID,
    line: UInt = #line,
    _ condition: @Sendable () async -> Bool
) async {
    do {
        try await waitUntil(what, file: file, line: line, condition)
    } catch {
        Issue.record(error)
    }
}

extension SurveyDeadline {
    static let anHour = SurveyDeadline(timeout: .seconds(3_600))
}
