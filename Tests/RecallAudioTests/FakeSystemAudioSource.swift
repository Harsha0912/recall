import Foundation
import RecallCore

@testable import RecallAudio

final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private let start: Date
    private let origin: ContinuousClock.Instant
    private var elapsed: TimeInterval = 0
    private var wallShift: TimeInterval = 0

    init(_ start: Date, origin: ContinuousClock.Instant = .now) {
        self.start = start
        self.origin = origin
    }

    var now: Date { lock.withLock { start.addingTimeInterval(elapsed + wallShift) } }

    var instant: ContinuousClock.Instant { lock.withLock { Self.steady(origin, elapsed) } }

    func set(_ date: Date) {
        lock.withLock { elapsed = date.timeIntervalSince(start) - wallShift }
    }

    func moveWallClock(by seconds: TimeInterval) {
        lock.withLock { wallShift += seconds }
    }

    func wall(at seconds: Double) -> Date {
        lock.withLock { start.addingTimeInterval(seconds + wallShift) }
    }

    func heard(at date: Date) -> ContinuousClock.Instant {
        lock.withLock { Self.steady(origin, date.timeIntervalSince(start) - wallShift) }
    }

    private static func steady(
        _ origin: ContinuousClock.Instant,
        _ seconds: TimeInterval
    ) -> ContinuousClock.Instant {
        origin + .nanoseconds(Int64((seconds * 1_000_000_000).rounded()))
    }
}

func heardMatchingWallClock(_ date: Date) -> ContinuousClock.Instant {
    .now + .nanoseconds(Int64((date.timeIntervalSinceNow * 1_000_000_000).rounded()))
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

    var isWaiting: Bool { lock.withLock { !waiting.isEmpty } }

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

    func finishOneAndHoldTheNext() {
        let resumed = lock.withLock {
            defer { waiting = [] }
            return waiting
        }
        resumed.forEach { $0.resume() }
    }

    private var beforeAnswer: (@Sendable () -> Void)?
    private var answers = 0
    private var nextAnswers: [AudioSilence] = []
    private var onAnswer: (@Sendable (Int) -> Void)?

    var answerCount: Int { lock.withLock { answers } }

    func answerNext(_ silences: [AudioSilence]) {
        lock.withLock { nextAnswers = silences }
    }

    func onEachAnswer(_ action: @escaping @Sendable (Int) -> Void) {
        lock.withLock { onAnswer = action }
    }

    func onNextAnswer(_ action: @escaping @Sendable () -> Void) {
        lock.withLock { beforeAnswer = action }
    }

    func answer() async -> AudioSilence {
        await withCheckedContinuation { continuation in
            let hangs = lock.withLock {
                if hanging { waiting.append(continuation) }
                return hanging
            }
            if !hangs { continuation.resume() }
        }
        let action = lock.withLock {
            defer { beforeAnswer = nil }
            return beforeAnswer
        }
        action?()
        let (count, watcher) = lock.withLock {
            answers += 1
            return (answers, onAnswer)
        }
        watcher?(count)
        return lock.withLock { nextAnswers.isEmpty ? silence : nextAnswers.removeFirst() }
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
    let delivery: AudioDelivery?
    private var apps: [ListedApp]
    private var filter: SystemAudioFilter?
    private var onSamples: (@Sendable (AudioSamples) -> Void)?
    private var onStop: (@Sendable (String) -> Void)?
    private(set) var startCount = 0
    private var appliedFilters: [SystemAudioFilter] = []
    var filters: [SystemAudioFilter] { lock.withLock { appliedFilters } }
    private var listingFails = false
    private var listings = 0
    private var nextListings: [[ListedApp]] = []
    private var onListing: (@Sendable (Int) -> Void)?
    private var failNextStart = false
    private var granted = AudioPermission.granted
    private var beforePermission: (@Sendable () -> Void)?

    var listingCount: Int { lock.withLock { listings } }

    private var holdsStarts = false
    private var heldStarts: [CheckedContinuation<Void, Never>] = []

    var isHoldingStart: Bool { lock.withLock { !heldStarts.isEmpty } }

    func holdStarts() { lock.withLock { holdsStarts = true } }

    func finishStarts() {
        let resumed = lock.withLock {
            defer {
                heldStarts = []
                holdsStarts = false
            }
            return heldStarts
        }
        resumed.forEach { $0.resume() }
    }

    private func waitWhileHeld() async -> Bool {
        guard lock.withLock({ holdsStarts }) else { return false }
        await withCheckedContinuation { continuation in
            let isHeld = lock.withLock {
                if holdsStarts { heldStarts.append(continuation) }
                return holdsStarts
            }
            if !isHeld { continuation.resume() }
        }
        return true
    }

    private var duringStart: (@Sendable () -> Void)?

    func onNextStart(_ action: @escaping @Sendable () -> Void) {
        lock.withLock { duringStart = action }
    }

    func failStartOnce() {
        lock.withLock { failNextStart = true }
    }

    func answerNext(_ lists: [[ListedApp]]) {
        lock.withLock { nextListings = lists }
    }

    func onEachListing(_ action: @escaping @Sendable (Int) -> Void) {
        lock.withLock { onListing = action }
    }

    func setPermission(_ permission: AudioPermission) {
        lock.withLock { granted = permission }
    }

    func onNextPermissionCheck(_ action: @escaping @Sendable () -> Void) {
        lock.withLock { beforePermission = action }
    }

    private let instant: @Sendable (Date) -> ContinuousClock.Instant

    func setListingFails(_ value: Bool) {
        lock.withLock { listingFails = value }
    }

    init(
        apps: [ListedApp],
        delivery: AudioDelivery? = nil,
        heard: @escaping @Sendable (Date) -> ContinuousClock.Instant = heardMatchingWallClock
    ) {
        self.apps = apps
        self.delivery = delivery
        self.instant = heard
    }

    var isRunning: Bool { lock.withLock { onSamples != nil } }

    func setApps(_ apps: [ListedApp]) {
        lock.withLock { self.apps = apps }
    }

    var bundleIDs: [String] { lock.withLock { apps.map(\.bundleID) } }

    var listed: [ListedApp] { lock.withLock { apps } }

    func permission() -> AudioPermission {
        let action = lock.withLock {
            defer { beforePermission = nil }
            return beforePermission
        }
        action?()
        return lock.withLock { granted }
    }

    func listedApps(session: Int) async throws -> [ListedApp] {
        let (listed, count, action) = try lock.withLock {
            listings += 1
            if listingFails { throw CocoaError(.featureUnsupported) }
            let listed = nextListings.isEmpty ? apps : nextListings.removeFirst()
            return (listed, listings, onListing)
        }
        action?(count)
        return listed
    }

    func start(
        session: Int,
        filter: SystemAudioFilter,
        authorized: @escaping @Sendable () -> Bool = { true },
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        if await waitWhileHeld(), !authorized() { throw CancellationError() }
        let action = try lock.withLock {
            startCount += 1
            if failNextStart {
                failNextStart = false
                throw CocoaError(.featureUnsupported)
            }
            use(filter)
            self.onSamples = onSamples
            self.onStop = onStop
            defer { duringStart = nil }
            return duringStart
        }
        action?()
    }

    private var leftOut: [ListedApp] = []
    private var named: Set<Int32> = []
    private var failingUpdates = 0

    func failUpdates(_ count: Int) {
        lock.withLock { failingUpdates = count }
    }

    private func use(_ filter: SystemAudioFilter) {
        self.filter = filter
        appliedFilters.append(filter)
        leftOut = Self.leftOut(by: filter, among: apps)
        named = []
        if case .naming(let wanted) = filter {
            named = Set(wanted.intersection(apps).map(\.processID))
        }
    }

    private static func leftOut(by filter: SystemAudioFilter, among apps: [ListedApp])
        -> [ListedApp]
    {
        switch filter {
        case .leavingOut(let excluded): apps.filter { excluded.contains($0.processID) }
        case .naming(let named): apps.filter { !named.contains($0) }
        case .only, .hearingNothing: []
        }
    }

    func leavesOut(_ app: ListedApp, session: Int) -> Bool {
        lock.withLock { filter != nil && leftOut.contains(app) }
    }

    func update(session: Int, filter: SystemAudioFilter) async throws {
        try lock.withLock {
            guard failingUpdates == 0 else {
                failingUpdates -= 1
                throw CocoaError(.featureUnsupported)
            }
            use(filter)
        }
    }

    func stop(session: Int) async {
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
        let (filter, named, onSamples) = lock.withLock { (self.filter, self.named, self.onSamples) }
        guard let filter, let onSamples else { return }
        let heard = sounds.filter { processID, _ in
            switch filter {
            case .hearingNothing: false
            case .only(let app): app.processID == processID
            case .naming: named.contains(processID)
            case .leavingOut(let excluded): !excluded.contains(processID)
            }
        }
        let level = heard.values.reduce(0, +)
        let piece = AudioChunk.transcriptionSampleRate / 10
        let pieces = Int((seconds * 10).rounded())
        for index in 0..<pieces {
            let date = start.addingTimeInterval(Double(index) / 10)
            let value = level == 0 ? 0 : level + step(index)
            onSamples(
                AudioSamples(
                    samples: Array(repeating: value, count: piece),
                    startedAt: date,
                    heardAt: instant(date)
                )
            )
        }
    }

    func push(
        _ samples: [Float],
        startingAt start: Date,
        captured: CaptureTime = .asHeard
    ) {
        guard let onSamples = lock.withLock({ filter == nil ? nil : self.onSamples }) else {
            return
        }
        let piece = AudioChunk.transcriptionSampleRate / 10
        for offset in stride(from: 0, to: samples.count, by: piece) {
            let end = min(offset + piece, samples.count)
            let date = start.addingTimeInterval(Double(offset) / TestAudio.rate)
            var part = AudioSamples(
                samples: Array(samples[offset..<end]),
                startedAt: date,
                heardAt: instant(date)
            )
            part.captured = captured
            onSamples(part)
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
    private var onChange: (@Sendable (AudioOutputEvent) -> Void)?
    private let canWatch: Bool
    private var readable = true
    private(set) var reads = 0

    init(_ list: [AudioProcess] = [], canWatch: Bool = true) {
        self.list = list
        self.canWatch = canWatch
    }

    private var nextStart: (@Sendable () -> Void)?

    func onNextStart(_ work: @escaping @Sendable () -> Void) {
        lock.withLock { nextStart = work }
    }

    var isWatching: Bool { lock.withLock { onChange != nil } }

    func start(onChange: @escaping @Sendable (AudioOutputEvent) -> Void) -> Bool {
        let action = lock.withLock {
            defer { nextStart = nil }
            self.onChange = canWatch ? onChange : nil
            return nextStart
        }
        action?()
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
        let (onChange, events) = lock.withLock {
            () -> ((@Sendable (AudioOutputEvent) -> Void)?, [AudioOutputEvent]) in
            let before = Dictionary(self.list.map { ($0.key, $0) }, uniquingKeysWith: { $1 })
            var events: [AudioOutputEvent] = []
            if Set(before.keys) != Set(list.map(\.key)) { events.append(.list) }
            for process in list {
                if let old = before[process.key], old.isRunningOutput != process.isRunningOutput {
                    events.append(.output(objectID: process.objectID))
                }
            }
            self.list = list
            return (self.onChange, events)
        }
        guard notify else { return }
        events.forEach { onChange?($0) }
    }

    func fire(_ event: AudioOutputEvent) {
        lock.withLock { onChange }?(event)
    }

    func setReadable(_ value: Bool) {
        lock.withLock { readable = value }
    }
}
