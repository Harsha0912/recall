import Foundation
import RecallCore
import Testing
import os

@testable import RecallAudio

private let caller = ListedApp(processID: 10, bundleID: "com.example.call")
private let browser = ListedApp(processID: 20, bundleID: "com.example.browser")
private let updateFailed = "the system audio filter could not be updated"

private final class StallingSource: SystemAudioSource, @unchecked Sendable {
    private let lock = NSLock()
    private let apps: [ListedApp]
    private var listingsLeft: Int
    private var stallsStarts: Bool
    private var failsUpdates: Bool
    private var stallsStops = false
    private var stalledStops: [CheckedContinuation<Void, Never>] = []
    private var stalledListings: [CheckedContinuation<Void, Never>] = []
    private var stalledStarts: [CheckedContinuation<Void, Never>] = []
    private var timedOut = 0
    private var listings = 0
    private var starts = 0
    private var updates = 0
    private var callbacks: [@Sendable (AudioSamples) -> Void] = []
    private var stops: [@Sendable (String) -> Void] = []
    private var filters: [SystemAudioFilter] = []

    init(
        apps: [ListedApp],
        answeringListings: Int = .max,
        stallingStarts: Bool = false,
        failingUpdates: Bool = false
    ) {
        self.apps = apps
        listingsLeft = answeringListings
        stallsStarts = stallingStarts
        failsUpdates = failingUpdates
    }

    var waitingListings: Int { lock.withLock { stalledListings.count } }

    var waitingStarts: Int { lock.withLock { stalledStarts.count } }

    var listingCount: Int { lock.withLock { listings } }

    var startCount: Int { lock.withLock { starts } }

    var updateCount: Int { lock.withLock { updates } }

    private var duringPermissionCheck: (@Sendable () -> Void)?

    func onNextPermissionCheck(_ action: @escaping @Sendable () -> Void) {
        lock.withLock { duringPermissionCheck = action }
    }

    func permission() -> AudioPermission {
        let action = lock.withLock {
            defer { duringPermissionCheck = nil }
            return duringPermissionCheck
        }
        action?()
        return .granted
    }

    func listedApps(session: Int) async throws -> [ListedApp] {
        let answers = lock.withLock { () -> Bool in
            listings += 1
            guard listingsLeft > 0 else { return false }
            listingsLeft -= 1
            return true
        }
        if !answers { await stall(listing: true) }
        return apps
    }

    func start(
        session: Int,
        filter: SystemAudioFilter,
        authorized: @escaping @Sendable () -> Bool,
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        let stalls = lock.withLock { () -> Bool in
            starts += 1
            callbacks.append(onSamples)
            stops.append(onStop)
            filters.append(filter)
            return stallsStarts
        }
        if stalls { await stall(listing: false) }
    }

    func update(session: Int, filter: SystemAudioFilter) async throws {
        let fails = lock.withLock { () -> Bool in
            updates += 1
            return failsUpdates
        }
        if fails { throw CocoaError(.featureUnsupported) }
    }

    func stop(session: Int) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let stalls = lock.withLock {
                if stallsStops { stalledStops.append(continuation) }
                return stallsStops
            }
            if !stalls { continuation.resume() }
        }
    }

    var waitingStops: Int { lock.withLock { stalledStops.count } }

    func stallStops(_ value: Bool) {
        lock.withLock { stallsStops = value }
    }

    func finishStops() {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            stallsStops = false
            defer { stalledStops.removeAll() }
            return stalledStops
        }
        waiting.forEach { $0.resume() }
    }

    func answerNewCalls() {
        lock.withLock {
            stallsStarts = false
            listingsLeft = .max
        }
    }

    var startFilters: [SystemAudioFilter] { lock.withLock { filters } }

    func stallNewStarts() { lock.withLock { stallsStarts = true } }

    func interrupt() { lock.withLock { stops.last }?("the capture was interrupted") }

    func emit(_ piece: AudioSamples, fromStart index: Int) {
        lock.withLock { callbacks[index] }(piece)
    }

    func setFailingUpdates(_ value: Bool) {
        lock.withLock { failsUpdates = value }
    }

    func outlastStalledListing() async {
        while !Task.isCancelled {
            let stalledOne = lock.withLock { () -> Bool in
                guard stalledListings.count > timedOut else { return false }
                timedOut += 1
                return true
            }
            if stalledOne { return }
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    func answerListings() {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            listingsLeft = .max
            defer { stalledListings.removeAll() }
            return stalledListings
        }
        waiting.forEach { $0.resume() }
    }

    func finishStarts() {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            stallsStarts = false
            defer { stalledStarts.removeAll() }
            return stalledStarts
        }
        waiting.forEach { $0.resume() }
    }

    private func stall(listing: Bool) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.withLock {
                if listing {
                    stalledListings.append(continuation)
                } else {
                    stalledStarts.append(continuation)
                }
            }
        }
    }
}

private final class SilenceAnswer: @unchecked Sendable {
    private let lock = NSLock()
    private var bundleIDs: Set<String> = []
    private var everything = false

    var current: AudioSilence {
        lock.withLock {
            AudioSilence(bundleIDs: bundleIDs, everything: everything, reason: "a private window")
        }
    }

    func leaveOutEverything(_ value: Bool) {
        lock.withLock { everything = value }
    }

    func leaveOut(_ ids: Set<String>) {
        lock.withLock { bundleIDs = ids }
    }
}

private final class StopReports: @unchecked Sendable {
    private let lock = NSLock()
    private var reasons: [String] = []

    var all: [String] { lock.withLock { reasons } }

    func record(_ reason: String) {
        lock.withLock { reasons.append(reason) }
    }
}

private func systemInput(
    _ source: StallingSource,
    silence: SilenceAnswer = SilenceAnswer(),
    refreshInterval: Duration? = nil,
    deadline: SurveyDeadline = SurveyDeadline(),
    sourceDeadline: SurveyDeadline = SurveyDeadline(),
    now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
    savedControl: @escaping @Sendable () -> RecordingState = { RecordingState(callMode: true) }
) -> SystemAudioInput {
    SystemAudioInput(
        silencedApps: { silence.current },
        source: source,
        savedControl: savedControl,
        runningApps: { [caller, browser] },
        now: now,
        refreshInterval: refreshInterval,
        deadline: deadline,
        sourceDeadline: sourceDeadline,
        ledger: AudioHoldLedger(write: { _ in }),
        logSurvey: { _ in },
        ownApp: nil,
        previews: PreviewAudioGate()
    )
}

private func systemRecorder(
    _ input: SystemAudioInput,
    timing: RetryTiming = .fast
) throws -> AudioRecorder {
    let context = try makeTestContext()
    return AudioRecorder(
        context: context,
        chunkHandler: CollectingHandler(),
        inputs: [.system: input],
        options: AudioRecorderOptions(streams: [.system]),
        timing: timing,
        workFolder: context.dataDirectory.appendingPathComponent("work"),
        watchesSleep: false
    )
}

private func surveyIsOverdue(_ input: SystemAudioInput) -> Bool {
    input.lock.withLock { input.surveyCalls.anyOverdue }
}

private func sourceIsOverdue(_ input: SystemAudioInput) -> Bool {
    input.lock.withLock { input.sourceCalls.anyOverdue }
}

@Suite(.timeLimit(.minutes(1))) struct SystemAudioRecoveryTests {
    enum PauseMoment: CaseIterable, Sendable {
        case never, savedWhileWaiting, whileWaiting, savedWhileStarting, whileStarting
        case savedAfterTheStartTimedOut, afterTheStartTimedOut, afterALostStartWasReplaced

        var stallsTheStart: Bool {
            ![.never, .savedWhileWaiting, .whileWaiting].contains(self)
        }

        var timesOut: Bool {
            [.savedAfterTheStartTimedOut, .afterTheStartTimedOut, .afterALostStartWasReplaced]
                .contains(self)
        }

        var isOnlySaved: Bool {
            [.savedWhileWaiting, .savedWhileStarting, .savedAfterTheStartTimedOut].contains(self)
        }

        var starts: Int {
            switch self {
            case .savedWhileWaiting, .whileWaiting: 1
            case .afterALostStartWasReplaced: 3
            default: 2
            }
        }
    }

    @Test(arguments: PauseMoment.allCases)
    func aPauseWhileSoundIsComingBackStartsAndSavesNothing(_ moment: PauseMoment) async throws {
        let context = try makeTestContext()
        let clock = TestClock(Date(timeIntervalSinceReferenceDate: 800_000_000))
        let source = StallingSource(apps: [caller])
        let deadline = TestTimer()
        let retries = TestTimer()
        let handler = CollectingHandler()
        let control = OSAllocatedUnfairLock(initialState: RecordingState(callMode: true))
        defer {
            source.finishStarts()
            deadline.setFiresAtOnce(true)
            deadline.releaseAll()
            retries.setFiresAtOnce(true)
            retries.releaseAll()
            try? FileManager.default.removeItem(at: context.dataDirectory)
        }
        let input = systemInput(
            source,
            sourceDeadline: SurveyDeadline(sleep: { _ in await deadline.wait() }),
            now: { clock.instant },
            savedControl: { control.withLock { $0 } }
        )
        let recorder = AudioRecorder(
            context: context,
            chunkHandler: handler,
            inputs: [.system: input],
            options: AudioRecorderOptions(streams: [.system], keepsSilence: true),
            timing: RetryTiming(wait: { _ in await retries.wait() }),
            workFolder: context.dataDirectory.appendingPathComponent("work"),
            watchesSleep: false,
            now: { clock.instant }
        )
        try await recorder.start()
        await recorder.apply(RecordingState(callMode: true))
        try #require(source.startCount == 1)

        source.interrupt()
        try #require(
            await eventually(within: 5) { await recorder.statusLine().contains("waiting to retry") }
        )
        let paused = RecordingState(paused: true, callMode: true)
        if moment.stallsTheStart { source.stallNewStarts() }
        if moment == .savedWhileWaiting || moment == .whileWaiting {
            control.withLock { $0 = paused }
        }
        if moment == .whileWaiting { await recorder.apply(paused) }
        retries.setFiresAtOnce(true)
        retries.releaseAll()
        if moment.stallsTheStart {
            try #require(await eventually(within: 5) { source.waitingStarts == 1 })
            retries.setFiresAtOnce(false)
            if moment.timesOut {
                deadline.setFiresAtOnce(true)
                deadline.releaseAll()
                try #require(
                    await eventually(within: 5) {
                        guard sourceIsOverdue(input) else { return false }
                        return await recorder.statusLine().contains("waiting to retry")
                    }
                )
                deadline.setFiresAtOnce(false)
                clock.set(clock.wall(at: 21))
            }
            if moment == .afterALostStartWasReplaced {
                source.answerNewCalls()
                retries.setFiresAtOnce(true)
                retries.releaseAll()
                try #require(
                    await eventually(within: 5) {
                        await recorder.statusLine().contains("system recording")
                    }
                )
                #expect(source.waitingStarts == 1)
            }
            control.withLock { $0 = paused }
            if !moment.isOnlySaved { await recorder.apply(paused) }
            if moment.timesOut { source.answerNewCalls() } else { source.finishStarts() }
            retries.setFiresAtOnce(true)
            retries.releaseAll()
        }
        if moment == .never {
            try #require(
                await eventually(within: 5) {
                    await recorder.statusLine().contains("system recording")
                }
            )
        } else {
            try await Task.sleep(for: .milliseconds(200))
        }

        try #require(source.startCount == moment.starts)
        source.finishStarts()
        #expect(await eventually(within: 5) { !sourceIsOverdue(input) })
        let piece = AudioSamples(
            samples: TestAudio.tone(seconds: 2),
            startedAt: clock.now,
            heardAt: clock.instant
        )
        for index in 0..<moment.starts { source.emit(piece, fromStart: index) }
        #expect((input.heldSeconds > 0) == (moment == .never))
        clock.set(clock.wall(at: 30))
        await input.refreshFilter()
        if moment == .never {
            #expect(await eventually(within: 5) { await recorder.isHoldingAudio() })
        } else {
            await recorder.apply(paused)
            #expect(
                await eventually(within: 5) {
                    await recorder.statusLine().contains("system off")
                }
            )
        }
        await recorder.stop()
        await recorder.waitForChunkHandler()
        #expect(source.startCount == moment.starts)
        #expect(handler.chunks.isEmpty == (moment != .never))
        let saved = try context.database.audioSegments.segments(
            from: .distantPast,
            to: .distantFuture
        )
        #expect(saved.isEmpty == (moment != .never))
    }

    @Test func nothingIsListenedToWhileSystemSoundIsStillClosing() async throws {
        let source = StallingSource(apps: [caller])
        let timer = TestTimer()
        defer {
            source.finishStops()
            timer.setFiresAtOnce(true)
            timer.releaseAll()
        }
        let input = systemInput(
            source,
            sourceDeadline: SurveyDeadline(sleep: { _ in await timer.wait() })
        )
        try await input.start(onSamples: { _ in }, onStop: { _ in })
        let before = input.speechPermission()
        #expect(before())
        source.stallStops(true)
        let stopping = Task { await input.stop() }
        try #require(await eventually(within: 5) { source.waitingStops == 1 })
        #expect(!before())
        #expect(!input.speechPermission()())
        timer.setFiresAtOnce(true)
        timer.releaseAll()
        await stopping.value
        #expect(input.isStillClosing)
        #expect(!before())
        #expect(!input.speechPermission()())
        source.finishStops()
        #expect(await eventually(within: 5) { !input.isStillClosing })
        #expect(!before())
        #expect(!input.speechPermission()())
    }

    @Test func aTimedOutSurveyKeepsOneWindowListingWaitingAndFailsClosed() async throws {
        let source = StallingSource(apps: [caller], answeringListings: 1)
        let input = systemInput(
            source,
            deadline: SurveyDeadline(sleep: { _ in await source.outlastStalledListing() })
        )
        try await input.start(onSamples: { _ in }, onStop: { _ in })

        for _ in 0..<3 {
            await input.refreshFilter()
        }

        #expect(source.waitingListings == 1)
        #expect(source.listingCount == 2)
        #expect(input.statusNote() == "silenced: the privacy check did not finish")

        await input.stop()
        do {
            try await input.start(onSamples: { _ in }, onStop: { _ in })
            Issue.record("system audio started while a window listing was still waiting")
        } catch {
            #expect("\(error)" == "the privacy check did not finish")
        }
        #expect(source.listingCount == 2)

        source.answerListings()
        #expect(await eventually(within: 5) { !surveyIsOverdue(input) })
        try await input.start(onSamples: { _ in }, onStop: { _ in })
        #expect(source.listingCount == 3)
        #expect(input.statusNote() == nil)
        await input.stop()
    }

    @Test func aLateWindowListingThatEndsBringsAFreshSurvey() async throws {
        let source = StallingSource(apps: [caller], answeringListings: 1)
        let input = systemInput(
            source,
            refreshInterval: .seconds(3600),
            deadline: SurveyDeadline(sleep: { _ in await source.outlastStalledListing() })
        )
        try await input.start(onSamples: { _ in }, onStop: { _ in })
        await input.refreshFilter()
        await input.refreshFilter()
        #expect(source.waitingListings == 1)
        #expect(input.statusNote() == "silenced: the privacy check did not finish")

        source.answerListings()

        #expect(await eventually(within: 5) { input.statusNote() == nil })
        #expect(source.waitingListings == 0)
        #expect(source.listingCount >= 3)
        await input.stop()
    }

    @Test func aSystemAudioStartThatNeverReturnsIsGivenUpAndRetriedOnceItEnds() async throws {
        let source = StallingSource(apps: [caller], stallingStarts: true)
        let timer = TestTimer()
        let retries = TestTimer()
        defer {
            timer.setFiresAtOnce(true)
            timer.releaseAll()
            retries.setFiresAtOnce(true)
            retries.releaseAll()
        }
        let input = systemInput(
            source,
            sourceDeadline: SurveyDeadline(sleep: { _ in await timer.wait() })
        )
        let recorder = try systemRecorder(
            input,
            timing: RetryTiming(wait: { _ in await retries.wait() })
        )
        try await recorder.start()
        let callStart = Task { await recorder.apply(RecordingState(callMode: true)) }
        #expect(await eventually(within: 5) { source.waitingStarts == 1 })

        timer.setFiresAtOnce(true)
        timer.releaseAll()
        await callStart.value
        timer.setFiresAtOnce(false)

        let stalled =
            "system waiting to retry (system audio capture did not respond), 0 clips saved"
        #expect(await recorder.statusLine() == stalled)
        await recorder.apply(RecordingState())
        #expect(await recorder.statusLine() == "system not answering, 0 clips saved")
        await recorder.apply(RecordingState(callMode: true))
        #expect(await recorder.statusLine() == stalled)
        #expect(source.startCount == 1)

        source.finishStarts()
        #expect(await eventually(within: 5) { !sourceIsOverdue(input) })
        retries.setFiresAtOnce(true)
        retries.releaseAll()

        #expect(
            await eventually(within: 5) {
                await recorder.statusLine().hasPrefix("system recording")
            }
        )
        #expect(source.startCount == 2)
        await recorder.stop()
    }

    @Test func aStartThatIsNeverAnsweredIsReplacedAndItsStreamDeliversNothing() async throws {
        let clock = TestClock(Date(timeIntervalSinceReferenceDate: 800_000_000))
        let source = StallingSource(apps: [caller], stallingStarts: true)
        let timer = TestTimer()
        defer {
            source.finishStarts()
            timer.setFiresAtOnce(true)
            timer.releaseAll()
        }
        let input = systemInput(
            source,
            sourceDeadline: SurveyDeadline(sleep: { _ in await timer.wait() }),
            now: { clock.instant }
        )
        let first = Task { try await input.start(onSamples: { _ in }, onStop: { _ in }) }
        #expect(await eventually(within: 5) { source.waitingStarts == 1 })
        timer.setFiresAtOnce(true)
        timer.releaseAll()
        await #expect(throws: SystemAudioNotResponding.self) { try await first.value }
        timer.setFiresAtOnce(false)
        source.answerNewCalls()
        #expect(await eventually(within: 5) { sourceIsOverdue(input) })

        clock.set(clock.wall(at: 19))
        await #expect(throws: SystemAudioNotResponding.self) {
            try await input.start(onSamples: { _ in }, onStop: { _ in })
        }
        #expect(source.startCount == 1)
        #expect(source.listingCount == 1)

        clock.set(clock.wall(at: 21))
        try await input.start(onSamples: { _ in }, onStop: { _ in })
        #expect(source.startCount == 2)
        #expect(source.listingCount == 2)
        #expect(source.waitingStarts == 1)

        let piece = AudioSamples(samples: [0.5], startedAt: clock.now, heardAt: clock.instant)
        source.emit(piece, fromStart: 0)
        #expect(input.heldSeconds == 0)
        source.finishStarts()
        #expect(await eventually(within: 5) { source.waitingStarts == 0 })
        source.emit(piece, fromStart: 0)
        #expect(input.heldSeconds == 0)
        source.emit(piece, fromStart: 1)
        #expect(input.heldSeconds > 0)
        await input.stop()
    }

    @Test func aWindowListingThatIsNeverAnsweredRestartsTheStreamWithANewListing() async throws {
        let clock = TestClock(Date(timeIntervalSinceReferenceDate: 800_000_000))
        let source = StallingSource(apps: [caller], answeringListings: 1)
        defer { source.answerListings() }
        let stops = StopReports()
        let input = systemInput(
            source,
            deadline: SurveyDeadline(sleep: { _ in await source.outlastStalledListing() }),
            now: { clock.instant }
        )
        try await input.start(onSamples: { _ in }, onStop: { stops.record($0) })
        await input.refreshFilter()
        source.answerNewCalls()
        clock.set(clock.wall(at: 19))
        await input.refreshFilter()
        #expect(source.listingCount == 2)
        #expect(stops.all.isEmpty)

        clock.set(clock.wall(at: 21))
        await input.refreshFilter()
        #expect(stops.all == ["system audio capture did not respond"])
        #expect(source.listingCount == 2)

        try await input.start(onSamples: { _ in }, onStop: { _ in })
        #expect(source.listingCount == 3)
        #expect(source.startCount == 2)
        #expect(source.waitingListings == 1)
        #expect(input.statusNote() == nil)
        source.answerListings()
        await input.refreshFilter()
        #expect(source.startCount == 2)
        #expect(input.statusNote() == nil)
        await input.stop()
    }

    @Test func aStartLostRightAfterAnInterruptionIsGivenUpSooner() async throws {
        let clock = TestClock(Date(timeIntervalSinceReferenceDate: 800_000_000))
        let source = StallingSource(apps: [caller])
        let timer = TestTimer()
        defer {
            source.finishStarts()
            timer.setFiresAtOnce(true)
            timer.releaseAll()
        }
        let input = systemInput(
            source,
            sourceDeadline: SurveyDeadline(sleep: { _ in await timer.wait() }),
            now: { clock.instant }
        )
        try await input.start(onSamples: { _ in }, onStop: { _ in })
        source.interrupt()
        await input.stop()
        source.stallNewStarts()
        let second = Task { try await input.start(onSamples: { _ in }, onStop: { _ in }) }
        #expect(await eventually(within: 5) { source.waitingStarts == 1 })
        timer.setFiresAtOnce(true)
        timer.releaseAll()
        await #expect(throws: SystemAudioNotResponding.self) { try await second.value }
        timer.setFiresAtOnce(false)
        source.answerNewCalls()
        #expect(await eventually(within: 5) { sourceIsOverdue(input) })

        clock.set(clock.wall(at: 4))
        await #expect(throws: SystemAudioNotResponding.self) {
            try await input.start(onSamples: { _ in }, onStop: { _ in })
        }
        clock.set(clock.wall(at: 6))
        try await input.start(onSamples: { _ in }, onStop: { _ in })
        #expect(source.startCount == 3)
        await input.stop()
    }

    @Test func aStopThatIsNeverAnsweredHoldsBackANewStreamForALimitedTime() async throws {
        let clock = TestClock(Date(timeIntervalSinceReferenceDate: 800_000_000))
        let source = StallingSource(apps: [caller])
        let timer = TestTimer()
        defer {
            source.finishStops()
            timer.setFiresAtOnce(true)
            timer.releaseAll()
        }
        let input = systemInput(
            source,
            sourceDeadline: SurveyDeadline(sleep: { _ in await timer.wait() }),
            now: { clock.instant }
        )
        try await input.start(onSamples: { _ in }, onStop: { _ in })
        source.stallStops(true)
        let stopping = Task { await input.stop() }
        #expect(await eventually(within: 5) { source.waitingStops == 1 })
        timer.setFiresAtOnce(true)
        timer.releaseAll()
        await stopping.value
        timer.setFiresAtOnce(false)
        source.stallStops(false)

        clock.set(clock.wall(at: 19))
        await #expect(throws: SystemAudioNotResponding.self) {
            try await input.start(onSamples: { _ in }, onStop: { _ in })
        }
        #expect(source.startCount == 1)

        clock.set(clock.wall(at: 21))
        try await input.start(onSamples: { _ in }, onStop: { _ in })
        #expect(source.startCount == 2)
        #expect(source.waitingStops == 1)
        let piece = AudioSamples(samples: [0.5], startedAt: clock.now, heardAt: clock.instant)
        source.emit(piece, fromStart: 0)
        #expect(input.heldSeconds == 0)
        await input.stop()
    }

    @Test func aStreamIsReplacedEvenWhenItsListRunsOutOfTimeMidCheck() async throws {
        let clock = TestClock(Date(timeIntervalSinceReferenceDate: 800_000_000))
        let source = StallingSource(apps: [caller], answeringListings: 1)
        defer { source.answerListings() }
        let stops = StopReports()
        let input = systemInput(
            source,
            deadline: SurveyDeadline(sleep: { _ in await source.outlastStalledListing() }),
            now: { clock.instant }
        )
        try await input.start(onSamples: { _ in }, onStop: { stops.record($0) })
        await input.refreshFilter()
        source.answerNewCalls()
        clock.set(clock.wall(at: 19))
        source.onNextPermissionCheck { clock.set(clock.wall(at: 21)) }
        await input.refreshFilter()
        #expect(source.listingCount == 2)
        #expect(stops.all.isEmpty)

        await input.refreshFilter()
        #expect(source.listingCount == 2)
        #expect(stops.all == ["system audio capture did not respond"])
        await input.stop()
    }

    @Test func eachCallGivenUpInARowWaitsLonger() {
        let began = ContinuousClock.now
        var calls = OverdueCalls()
        var now = began
        for wait in [20, 40, 80, 120, 120] {
            let call = calls.beginOverdue(at: now)
            now += .seconds(wait - 1)
            let early = calls.giveUp(at: now)
            #expect(!early)
            #expect(calls.anyOverdue)
            now += .seconds(1)
            let due = calls.giveUp(at: now)
            #expect(due)
            #expect(!calls.anyOverdue)
            let ended = calls.end(call)
            #expect(!ended)
        }
        calls.answered()
        _ = calls.beginOverdue(at: now)
        let afterAnAnswer = calls.giveUp(at: now + .seconds(20))
        #expect(afterAnAnswer)

        calls.interrupted()
        for wait in [5, 10, 20] {
            _ = calls.beginOverdue(at: now)
            now += .seconds(wait - 1)
            let early = calls.giveUp(at: now)
            #expect(!early)
            now += .seconds(1)
            let due = calls.giveUp(at: now)
            #expect(due)
        }
    }

    @Test func soundComesBackAfterEveryInterruptionHoweverMany() async throws {
        let source = StallingSource(apps: [caller, browser])
        let recorder = try systemRecorder(systemInput(source))
        try await recorder.start()
        await recorder.apply(RecordingState(callMode: true))
        for count in 1...25 {
            #expect(
                await eventually(within: 10) {
                    await recorder.statusLine().hasPrefix("system recording")
                }
            )
            #expect(source.startCount == count)
            source.interrupt()
            #expect(await eventually(within: 10) { source.startCount == count + 1 })
        }
        #expect(source.listingCount == 26)
        await recorder.stop()
    }

    @Test func eachRestartAfterAnInterruptionFollowsTheNewestPrivacyCheck() async throws {
        let source = StallingSource(apps: [caller, browser])
        let silence = SilenceAnswer()
        let input = systemInput(source, silence: silence)
        let recorder = try systemRecorder(input)
        try await recorder.start()
        await recorder.apply(RecordingState(callMode: true))
        #expect(await eventually(within: 5) { source.startCount == 1 })

        silence.leaveOut([browser.bundleID])
        source.interrupt()
        #expect(await eventually(within: 10) { source.startCount == 2 })
        silence.leaveOutEverything(true)
        source.interrupt()
        #expect(await eventually(within: 10) { source.startCount == 3 })
        #expect(
            source.startFilters == [
                .leavingOut([]), .leavingOut([browser.processID]), .hearingNothing,
            ]
        )
        await recorder.stop()
    }

    @Test func aFilterUpdateThatKeepsFailingRestartsTheStreamWithAFreshSurvey() async throws {
        let source = StallingSource(apps: [caller, browser], failingUpdates: true)
        let silence = SilenceAnswer()
        let input = systemInput(source, silence: silence)
        let recorder = try systemRecorder(input)
        try await recorder.start()
        await recorder.apply(RecordingState(callMode: true))
        #expect(
            await eventually(within: 5) {
                await recorder.statusLine().hasPrefix("system recording")
            }
        )
        silence.leaveOut([browser.bundleID])

        for _ in 0..<2 {
            await input.refreshFilter()
        }
        #expect(source.startCount == 1)
        #expect(await recorder.statusLine().contains("silenced: \(updateFailed)"))

        await input.refreshFilter()

        #expect(source.updateCount == 3)
        #expect(await eventually(within: 5) { source.startCount == 2 })
        #expect(
            await eventually(within: 5) {
                await recorder.statusLine().hasPrefix("system recording")
            }
        )
        #expect(input.statusNote() == nil)
        #expect(source.updateCount == 3)
        await recorder.stop()
    }

    @Test func onlyFilterUpdatesThatFailInARowRestartTheStream() async throws {
        let source = StallingSource(apps: [caller, browser], failingUpdates: true)
        let silence = SilenceAnswer()
        let stops = StopReports()
        let input = systemInput(source, silence: silence)
        try await input.start(onSamples: { _ in }, onStop: { stops.record($0) })
        silence.leaveOut([browser.bundleID])

        for _ in 0..<2 {
            await input.refreshFilter()
        }
        source.setFailingUpdates(false)
        await input.refreshFilter()
        #expect(input.statusNote() == nil)

        source.setFailingUpdates(true)
        silence.leaveOut([])
        for _ in 0..<2 {
            await input.refreshFilter()
        }
        #expect(stops.all.isEmpty)
        #expect(input.statusNote() == "silenced: \(updateFailed)")

        await input.refreshFilter()
        await input.refreshFilter()

        #expect(source.updateCount == 7)
        #expect(stops.all == [updateFailed])
        await input.stop()
    }
}
