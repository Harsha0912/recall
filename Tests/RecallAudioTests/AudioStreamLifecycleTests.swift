import Foundation
import RecallProcessTestSupport
import ScreenCaptureKit
import Testing

@testable import RecallAudio

private enum Failure: Error, Hashable {
    case registration
    case start
    case removal
    case stop
}

private struct Gate: Sendable {
    private let pair = AsyncStream<Void>.makeStream()

    func open() {
        pair.continuation.finish()
    }

    func wait() async {
        for await _ in pair.stream {}
    }
}

private final class Capture: @unchecked Sendable {
    let entered = Gate()
    let resume = Gate()
    let stopReleasesStart: Bool
    var registered: Bool { lock.withLock { additions.count == 2 } }
    var sawStop: Bool { lock.withLock { stops > 0 } }
    let failures: Set<Failure>
    let cancelAfterRegistration: Bool
    private let lock = NSLock()
    private var additions: [SCStreamOutputType] = []
    private var removals: [SCStreamOutputType] = []
    private var starts = 0
    private var stops = 0
    private var reports: [String] = []

    init(
        failures: Set<Failure> = [],
        paused: Bool = false,
        stopReleasesStart: Bool = false,
        cancelAfterRegistration: Bool = false
    ) {
        self.failures = failures
        self.stopReleasesStart = stopReleasesStart
        self.cancelAfterRegistration = cancelAfterRegistration
        if !paused { resume.open() }
    }

    func add(_ type: SCStreamOutputType) throws {
        lock.withLock { additions.append(type) }
        if type == .screen {
            if failures.contains(.registration) { throw Failure.registration }
            if cancelAfterRegistration { withUnsafeCurrentTask { $0?.cancel() } }
        }
    }

    func remove(_ type: SCStreamOutputType) throws {
        lock.withLock { removals.append(type) }
        if type == .audio, failures.contains(.removal) { throw Failure.removal }
    }

    func start() async throws {
        lock.withLock { starts += 1 }
        entered.open()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            Task {
                await resume.wait()
                continuation.resume()
            }
        }
        if failures.contains(.start) { throw Failure.start }
    }

    func stop() throws {
        lock.withLock { stops += 1 }
        if stopReleasesStart { resume.open() }
        if failures.contains(.stop) { throw Failure.stop }
    }

    func report(_ reason: String) {
        lock.withLock { reports.append(reason) }
    }

    func check(
        removed: [SCStreamOutputType] = [.audio, .screen],
        starts: Int = 1,
        stops: Int = 0,
        reports: [String] = [],
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let snapshot = lock.withLock {
            (additions, removals, self.starts, self.stops, self.reports)
        }
        #expect(snapshot.0 == [.audio, .screen], sourceLocation: sourceLocation)
        #expect(snapshot.1 == removed, sourceLocation: sourceLocation)
        #expect(snapshot.2 == starts, sourceLocation: sourceLocation)
        #expect(snapshot.3 == stops, sourceLocation: sourceLocation)
        #expect(snapshot.4 == reports, sourceLocation: sourceLocation)
    }
}

private final class Driver: AudioStreamDriver {
    typealias Stream = Capture

    let lifecycle = AudioStreamLifecycle<Driver, Int>()

    func add(_ type: SCStreamOutputType, to stream: Capture) throws {
        try stream.add(type)
    }

    func remove(_ type: SCStreamOutputType, from stream: Capture) throws {
        try stream.remove(type)
    }

    func startCapture(_ stream: Capture, authorized: @Sendable () -> Bool) async throws {
        guard authorized() else { throw CancellationError() }
        try await stream.start()
    }

    func stopCapture(_ stream: Capture) async throws {
        try stream.stop()
    }

    func start(
        _ stream: Capture,
        session: Int = 0,
        authorized: @escaping @Sendable () -> Bool = { true }
    ) async throws {
        try await lifecycle.start(
            stream,
            driver: self,
            session: session,
            excluded: [10: "app-\(session)"],
            authorized: authorized,
            onSamples: { _ in },
            onStop: { stream.report($0) }
        )
    }

    func stop(_ session: Int) async {
        await lifecycle.stop(session: session, driver: self)
    }

    func fail(_ stream: Capture) {
        lifecycle.didStop(stream, driver: self, reason: "failed")
    }

    var cleared: Bool {
        lifecycle.withLock {
            $0.callbacks.stream == nil && $0.callbacks.onSamples == nil
                && $0.callbacks.onStop == nil && $0.callbacks.resampler == nil
                && $0.leftOut.isEmpty
        }
    }

    func active(_ stream: Capture, session: Int) -> Bool {
        lifecycle.withLock {
            $0.callbacks.stream === stream && $0.callbacks.onSamples != nil
                && $0.callbacks.onStop != nil && $0.leftOut == [10: "app-\(session)"]
        }
    }
}

@Suite(.timeLimit(.minutes(10)))
struct AudioStreamLifecycleTests {
    @Test func failedScreenRegistrationRollsBackAudio() async {
        let driver = Driver()
        let stream = Capture(failures: [.registration, .removal])
        await #expect(throws: Failure.registration) { try await driver.start(stream) }
        await driver.stop(1)
        #expect(driver.cleared)
        stream.check(removed: [.audio], starts: 0)
    }

    @Test func lockDuringRegistrationRemovesBothOutputsWithoutStarting() async {
        let driver = Driver()
        let stream = Capture()
        await #expect(throws: CancellationError.self) {
            try await driver.start(stream, authorized: { !stream.registered })
        }
        #expect(driver.cleared)
        stream.check(starts: 0)
    }

    @Test func cancellationDuringAuthorizationRetiresOutputsWithoutNativeStart() async {
        let driver = Driver()
        let stream = Capture()
        let work = Task {
            try await driver.start(stream) {
                withUnsafeCurrentTask { $0?.cancel() }
                return true
            }
        }
        await #expect(throws: CancellationError.self) { try await work.value }
        #expect(driver.cleared)
        stream.check(starts: 0)
    }

    @Test func cancelledRegistrationRemovesBothOutputsBeforeStart() async {
        let driver = Driver()
        let stream = Capture(cancelAfterRegistration: true)
        let work = Task { try await driver.start(stream) }
        await #expect(throws: CancellationError.self) { try await work.value }
        #expect(driver.cleared)
        stream.check(starts: 0)
    }

    @Test func staleRegistrationCannotClearCurrentExclusions() async throws {
        let driver = Driver()
        await driver.stop(1)
        let active = Capture()
        try await driver.start(active, session: 1)
        let stale = Capture()
        await #expect(throws: CancellationError.self) { try await driver.start(stale) }
        stale.check(starts: 0)
        #expect(driver.active(active, session: 1))
        active.check(removed: [])
        await driver.stop(2)
        active.check(stops: 1)
    }

    @Test func failedStartClearsCallbacksAndPreservesTheError() async {
        let driver = Driver()
        let stream = Capture(failures: [.start, .removal])
        await #expect(throws: Failure.start) { try await driver.start(stream) }
        #expect(driver.cleared)
        driver.fail(stream)
        await driver.stop(1)
        stream.check()
    }

    @Test(arguments: [true, false])
    func repeatedStopRemovesBothOutputsOnce(stopFails: Bool) async throws {
        let driver = Driver()
        let stream = Capture(failures: stopFails ? [.stop, .removal] : [])
        try await driver.start(stream)
        #expect(driver.active(stream, session: 0))
        await driver.stop(1)
        #expect(driver.cleared)
        await driver.stop(1)
        await driver.stop(2)
        driver.fail(stream)
        stream.check(stops: 1)
    }

    @Test func delegateFailureClearsExclusionsAndReportsOnce() async throws {
        let driver = Driver()
        let stream = Capture(failures: [.removal])
        try await driver.start(stream)
        #expect(driver.active(stream, session: 0))
        driver.fail(stream)
        #expect(driver.cleared)
        driver.fail(stream)
        await driver.stop(1)
        stream.check(reports: ["failed"])
    }

    @Test func cancellationDetachesBeforeLateSuccess() async throws {
        let driver = Driver()
        let stream = Capture(paused: true)
        let work = Task { try await driver.start(stream) }
        await stream.entered.wait()
        defer { stream.resume.open() }
        work.cancel()
        try await waitUntil("the stream to see the stop") { stream.sawStop }
        #expect(driver.cleared)
        stream.check(stops: 1)
        await driver.stop(1)
        stream.resume.open()
        await #expect(throws: CancellationError.self) { try await work.value }
        stream.check(stops: 2)
    }

    @Test(arguments: [true, false])
    func pendingStartupCanDependOnAnExplicitStop(cancel: Bool) async throws {
        let driver = Driver()
        let stream = Capture(failures: [.start], paused: true, stopReleasesStart: true)
        let work = Task { try await driver.start(stream) }
        await stream.entered.wait()
        defer { stream.resume.open() }
        if cancel {
            work.cancel()
        } else {
            await driver.stop(1)
        }
        try await waitUntil("the stream to see the stop") { stream.sawStop }
        await #expect(throws: Failure.start) { try await work.value }
        stream.check(stops: 1)
        #expect(driver.cleared)
        await driver.stop(1)
        let replacement = Capture()
        try await driver.start(replacement, session: 1)
        #expect(driver.active(replacement, session: 1))
        await driver.stop(2)
        replacement.check(stops: 1)
    }

    @Test func delegateFailureDuringStartCannotClearSameSessionReplacement() async throws {
        let driver = Driver()
        let old = Capture(paused: true)
        let work = Task { try await driver.start(old) }
        await old.entered.wait()
        defer { old.resume.open() }
        driver.fail(old)
        #expect(driver.cleared)
        old.check(reports: ["failed"])
        let replacement = Capture()
        try await driver.start(replacement)
        work.cancel()
        old.resume.open()
        await #expect(throws: CancellationError.self) { try await work.value }
        old.check(stops: 1, reports: ["failed"])
        #expect(driver.active(replacement, session: 0))
        replacement.check(removed: [])
        await driver.stop(1)
        replacement.check(stops: 1)
    }

    @Test(arguments: [true, false])
    func lateStartCannotDisturbReplacement(fails: Bool) async throws {
        let driver = Driver()
        let old = Capture(failures: fails ? [.start] : [], paused: true)
        let work = Task { try await driver.start(old) }
        await old.entered.wait()
        defer { old.resume.open() }
        await driver.stop(1)
        #expect(driver.cleared)
        old.check(stops: 1)
        let replacement = Capture()
        try await driver.start(replacement, session: 1)
        await driver.stop(1)
        driver.fail(old)
        old.resume.open()
        if fails {
            await #expect(throws: Failure.start) { try await work.value }
        } else {
            await #expect(throws: CancellationError.self) { try await work.value }
        }
        old.check(stops: fails ? 1 : 2)
        #expect(driver.active(replacement, session: 1))
        replacement.check(removed: [])
        await driver.stop(2)
        replacement.check(stops: 1)
    }

    @Test func switchingMovesTheSpareAndStopsTheOldStream() async throws {
        let (driver, spare) = (Driver(), Driver())
        let (old, new) = (Capture(), Capture())
        try await driver.start(old)
        try await spare.start(new)

        let closing = driver.lifecycle.switchTo(spare.lifecycle, session: 0, driver: driver)
        await closing?.value

        #expect(closing != nil)
        #expect(spare.cleared)
        #expect(driver.active(new, session: 0))
        old.check(stops: 1)
        new.check(removed: [])
        spare.fail(new)
        driver.fail(old)
        old.check(stops: 1)
        driver.fail(new)
        new.check(reports: ["failed"])
    }

    @Test func aSpareThatIsStillOpeningIsNotTaken() async throws {
        let (driver, spare) = (Driver(), Driver())
        let (old, new) = (Capture(), Capture(paused: true))
        try await driver.start(old)
        let work = Task { try await spare.start(new) }
        await new.entered.wait()

        #expect(driver.lifecycle.switchTo(spare.lifecycle, session: 0, driver: driver) == nil)
        #expect(driver.active(old, session: 0))

        await spare.lifecycle.close(driver: spare)
        #expect(spare.cleared)
        new.resume.open()
        await #expect(throws: CancellationError.self) { try await work.value }
        old.check(removed: [])
        await driver.stop(1)
    }

    @Test func aStoppedSessionTakesNoSpare() async throws {
        let (driver, spare) = (Driver(), Driver())
        let (old, new) = (Capture(), Capture())
        try await driver.start(old)
        try await spare.start(new)
        await driver.stop(1)

        #expect(driver.lifecycle.switchTo(spare.lifecycle, session: 0, driver: driver) == nil)
        #expect(driver.cleared)

        await spare.lifecycle.close(driver: spare)
        new.check(stops: 1)
    }

    @Test(arguments: [true, false])
    func stoppingTheInputStopsASpareInTheRealLifecycle(whileOpening: Bool) async throws {
        let source = LifecycleSource(spare: Capture(paused: whileOpening, stopReleasesStart: true))
        let clock = TestClock(Date(timeIntervalSinceReferenceDate: 800_000_000))
        let watch = FakeOutputWatch([
            AudioProcess(
                objectID: 1,
                processID: 10,
                bundleID: "com.example.call",
                isRunningOutput: true
            )
        ])
        let input = SystemAudioInput(
            silencedApps: { AudioSilence(bundleIDs: []) },
            source: source,
            runningApps: { [] },
            now: { clock.instant },
            refreshInterval: nil,
            deadline: .anHour,
            sourceDeadline: .anHour,
            filterDeadline: .anHour,
            listenDeadline: .anHour,
            outputWatch: watch,
            ledger: AudioHoldLedger(write: { _ in }),
            ownApp: nil
        )
        try await input.start(onSamples: { _ in }, onStop: { _ in })
        for second in stride(from: 0.0, to: 8, by: 2) {
            source.hearZeros(from: clock.wall(at: second), heardAt: clock.instant)
            clock.set(clock.wall(at: second + 2))
            await input.refreshFilter()
        }
        await source.spareStream.entered.wait()
        #expect(source.spareStream.registered)

        await input.stop()

        #expect(source.spareStream.sawStop)
        #expect(source.spare.cleared)
        #expect(source.main.cleared)
        #expect(!input.isStillClosing)
    }
}

private final class LifecycleSource: SystemAudioSource, @unchecked Sendable {
    let main = Driver()
    let spare = Driver()
    let spareStream: Capture

    init(spare: Capture) { spareStream = spare }

    func hearZeros(from start: Date, heardAt: ContinuousClock.Instant) {
        let send = main.lifecycle.withLock { $0.callbacks.onSamples }
        send?(
            AudioSamples(
                samples: Array(repeating: 0, count: 2 * AudioChunk.transcriptionSampleRate),
                startedAt: start,
                heardAt: heardAt
            )
        )
    }

    func permission() -> AudioPermission { .granted }

    func listedApps(session: Int) async throws -> [ListedApp] { [] }

    func start(
        session: Int,
        filter: SystemAudioFilter,
        authorized: @escaping @Sendable () -> Bool,
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        try await main.lifecycle.start(
            Capture(),
            driver: main,
            session: session,
            excluded: [:],
            authorized: authorized,
            onSamples: onSamples,
            onStop: onStop
        )
    }

    func openSpare(
        session: Int,
        filter: SystemAudioFilter,
        authorized: @escaping @Sendable () -> Bool,
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        try await spare.lifecycle.start(
            spareStream,
            driver: spare,
            session: 0,
            excluded: [:],
            authorized: authorized,
            onSamples: onSamples,
            onStop: onStop
        )
    }

    func switchToSpare(session: Int) -> Task<Void, Never>? {
        main.lifecycle.switchTo(spare.lifecycle, session: session, driver: main)
    }

    func closeSpare() async { await spare.lifecycle.close(driver: spare) }

    func update(session: Int, filter: SystemAudioFilter) async throws {}

    func stop(session: Int) async { await main.stop(session) }
}
