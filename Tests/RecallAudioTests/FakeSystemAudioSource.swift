import Foundation
import RecallCore

@testable import RecallAudio

final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date) {
        current = start
    }

    var now: Date { lock.withLock { current } }

    func set(_ date: Date) {
        lock.withLock { current = date }
    }
}

final class FakeSurvey: @unchecked Sendable {
    private let lock = NSLock()
    private var silence: AudioSilence

    init(_ silence: AudioSilence) {
        self.silence = silence
    }

    func set(_ silence: AudioSilence) {
        lock.withLock { self.silence = silence }
    }

    func current() -> AudioSilence {
        lock.withLock { silence }
    }

    private var hanging = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func hang() {
        lock.withLock { hanging = true }
    }

    func stopHanging() {
        let resumed = lock.withLock {
            defer {
                hanging = false
                waiting = []
            }
            return waiting
        }
        resumed.forEach { $0.resume() }
    }

    func answer() async -> AudioSilence {
        await withCheckedContinuation { continuation in
            let hangs = lock.withLock {
                if hanging { waiting.append(continuation) }
                return hanging
            }
            if !hangs { continuation.resume() }
        }
        return current()
    }
}

final class TestTimer: @unchecked Sendable {
    private let lock = NSLock()
    private var firesAtOnce = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func setFiresAtOnce(_ value: Bool) {
        lock.withLock { firesAtOnce = value }
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            let now = lock.withLock {
                if !firesAtOnce { waiting.append(continuation) }
                return firesAtOnce
            }
            if now { continuation.resume() }
        }
    }

    func releaseAll() {
        let resumed = lock.withLock {
            defer { waiting = [] }
            return waiting
        }
        resumed.forEach { $0.resume() }
    }
}

final class FakeSystemAudioSource: SystemAudioSource, @unchecked Sendable {
    private let lock = NSLock()
    private var apps: [ListedApp]
    private var filter: SystemAudioFilter?
    private var onSamples: (@Sendable (AudioSamples) -> Void)?
    private var onStop: (@Sendable (String) -> Void)?
    private(set) var startCount = 0
    private(set) var filters: [SystemAudioFilter] = []
    private var listingFails = false

    func setListingFails(_ value: Bool) {
        lock.withLock { listingFails = value }
    }

    init(apps: [ListedApp]) {
        self.apps = apps
    }

    var isRunning: Bool { lock.withLock { onSamples != nil } }

    func setApps(_ apps: [ListedApp]) {
        lock.withLock { self.apps = apps }
    }

    var bundleIDs: [String] { lock.withLock { apps.map(\.bundleID) } }

    func permission() -> AudioPermission { .granted }

    func listedApps() async throws -> [ListedApp] {
        try lock.withLock {
            if listingFails { throw CocoaError(.featureUnsupported) }
            return apps
        }
    }

    func start(
        filter: SystemAudioFilter,
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        lock.withLock {
            startCount += 1
            self.filter = filter
            filters.append(filter)
            self.onSamples = onSamples
            self.onStop = onStop
        }
    }

    func update(filter: SystemAudioFilter) async throws {
        lock.withLock {
            self.filter = filter
            filters.append(filter)
        }
    }

    func stop() async {
        lock.withLock {
            onSamples = nil
            onStop = nil
            filter = nil
        }
    }

    func play(
        _ sounds: [Int32: Float],
        seconds: Double,
        from start: Date,
        step: (Int) -> Float = { _ in 0 }
    ) {
        let (filter, onSamples) = lock.withLock { (self.filter, self.onSamples) }
        guard let filter, let onSamples else { return }
        let heard = sounds.filter { processID, _ in
            switch filter {
            case .hearingNothing: false
            case .leavingOut(let excluded): !excluded.contains(processID)
            }
        }
        let level = heard.values.reduce(0, +)
        let piece = AudioChunk.transcriptionSampleRate / 10
        let pieces = Int((seconds * 10).rounded())
        for index in 0..<pieces {
            let date = start.addingTimeInterval(Double(index) / 10)
            let value = level == 0 ? 0 : level + step(index)
            onSamples(AudioSamples(samples: Array(repeating: value, count: piece), startedAt: date))
        }
    }

    func push(_ samples: [Float], startingAt start: Date) {
        guard let onSamples = lock.withLock({ filter == nil ? nil : self.onSamples }) else {
            return
        }
        let piece = AudioChunk.transcriptionSampleRate / 10
        for offset in stride(from: 0, to: samples.count, by: piece) {
            let end = min(offset + piece, samples.count)
            let date = start.addingTimeInterval(Double(offset) / TestAudio.rate)
            onSamples(AudioSamples(samples: Array(samples[offset..<end]), startedAt: date))
        }
    }

    func interrupt() {
        let onStop = lock.withLock {
            defer {
                self.onSamples = nil
                self.onStop = nil
                self.filter = nil
            }
            return self.onStop
        }
        onStop?("the audio device changed")
    }
}

final class FakeWindowEvents: WindowEventWatch, @unchecked Sendable {
    private let lock = NSLock()
    private var onEvent: (@Sendable () -> Void)?

    func start(onEvent: @escaping @Sendable () -> Void) {
        lock.withLock { self.onEvent = onEvent }
    }

    func stop() {
        lock.withLock { onEvent = nil }
    }

    func fire() {
        lock.withLock { onEvent }?()
    }
}

final class FakeOutputWatch: AudioOutputWatch, @unchecked Sendable {
    private let lock = NSLock()
    private var list: [AudioProcess]
    private var onChange: (@Sendable () -> Void)?
    private let canWatch: Bool
    private var readable = true
    private(set) var reads = 0

    init(_ list: [AudioProcess] = [], canWatch: Bool = true) {
        self.list = list
        self.canWatch = canWatch
    }

    func start(onChange: @escaping @Sendable () -> Void) -> Bool {
        lock.withLock { self.onChange = canWatch ? onChange : nil }
        return canWatch
    }

    func stop() {
        lock.withLock { onChange = nil }
    }

    func processes() -> [AudioProcess]? {
        lock.withLock {
            reads += 1
            return readable ? list : nil
        }
    }

    func set(_ list: [AudioProcess], notify: Bool = true) {
        let onChange = lock.withLock {
            self.list = list
            return self.onChange
        }
        if notify { onChange?() }
    }

    func setReadable(_ value: Bool) {
        lock.withLock { readable = value }
    }
}
