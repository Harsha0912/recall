import Foundation
import RecallCore
import Testing
import os

@testable import RecallAudio

private let caller = ListedApp(processID: 10, bundleID: "com.example.call")
private let browser = ListedApp(processID: 20, bundleID: "com.example.browser")

private final class LosingSource: SystemAudioSource, @unchecked Sendable {
    enum Call: Hashable, Sendable {
        case listing, start, update
    }

    private let lock = NSLock()
    private var losing: [Call: Int] = [:]
    private var held: [Call: [CheckedContinuation<Void, Never>]] = [:]
    private var lost: [Call: Int] = [:]
    private var timedOut: [Call: Int] = [:]
    private var counts: [Call: Int] = [:]
    private var stopped: [Int] = []
    private var failsUpdates = false
    private var onSamples: (@Sendable (AudioSamples) -> Void)?
    private var onStop: (@Sendable (String) -> Void)?

    var stoppedSessions: [Int] { lock.withLock { stopped } }

    func count(_ call: Call) -> Int { lock.withLock { counts[call, default: 0] } }

    func lose(_ call: Call, times: Int = 1) { lock.withLock { losing[call] = times } }

    func failUpdates() { lock.withLock { failsUpdates = true } }

    func permission() -> AudioPermission { .granted }

    func listedApps(session: Int) async throws -> [ListedApp] {
        await answer(.listing)
        return [caller, browser]
    }

    func start(
        session: Int,
        filter: SystemAudioFilter,
        authorized: @escaping @Sendable () -> Bool,
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        lock.withLock {
            self.onSamples = onSamples
            self.onStop = onStop
        }
        await answer(.start)
    }

    func update(session: Int, filter: SystemAudioFilter) async throws {
        await answer(.update)
        if lock.withLock({ failsUpdates }) { throw CocoaError(.featureUnsupported) }
    }

    func stop(session: Int) async { lock.withLock { stopped.append(session) } }

    func interrupt() { lock.withLock { onStop }?("the capture was interrupted") }

    func push(_ piece: AudioSamples) { lock.withLock { onSamples }?(piece) }

    func outlast(_ call: Call) async {
        while !Task.isCancelled {
            let isLost = lock.withLock { () -> Bool in
                guard lost[call, default: 0] > timedOut[call, default: 0], !Task.isCancelled
                else { return false }
                timedOut[call, default: 0] += 1
                return true
            }
            if isLost { return }
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    func waitUntilLost(_ call: Call, times: Int) async {
        while !Task.isCancelled, lock.withLock({ lost[call, default: 0] }) < times {
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    func answerOldest(_ call: Call) {
        let oldest = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            guard held[call]?.isEmpty == false else { return nil }
            return held[call]?.removeFirst()
        }
        oldest?.resume()
    }

    func answerAll() {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            defer { held = [:] }
            losing = [:]
            return held.values.flatMap { $0 }
        }
        waiting.forEach { $0.resume() }
    }

    private func answer(_ call: Call) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let isLost = lock.withLock { () -> Bool in
                counts[call, default: 0] += 1
                guard losing[call, default: 0] > 0 else { return false }
                losing[call, default: 0] -= 1
                lost[call, default: 0] += 1
                held[call, default: []].append(continuation)
                return true
            }
            if !isLost { continuation.resume() }
        }
    }
}

private func untilCancelled() async {
    while !Task.isCancelled { try? await Task.sleep(for: .seconds(3_600)) }
}

private struct GiveUpRig: Sendable {
    let clock = TestClock(Date(timeIntervalSinceReferenceDate: 800_000_000))
    let source = LosingSource()
    let excluded = OSAllocatedUnfairLock<Set<String>>(initialState: [])
    let stops = OSAllocatedUnfairLock<[String]>(initialState: [])
    let input: SystemAudioInput

    init() {
        let (clock, source, excluded) = (clock, source, excluded)
        input = SystemAudioInput(
            silencedApps: { AudioSilence(bundleIDs: excluded.withLock { $0 }) },
            source: source,
            runningApps: { [caller, browser] },
            now: { clock.instant },
            refreshInterval: nil,
            deadline: SurveyDeadline(sleep: { _ in await source.outlast(.listing) }),
            sourceDeadline: SurveyDeadline(sleep: { _ in await source.outlast(.start) }),
            filterDeadline: SurveyDeadline(sleep: { _ in await untilCancelled() }),
            waitForBlockedUpdate: { await untilCancelled() },
            ledger: AudioHoldLedger(write: { _ in }),
            logSurvey: { _ in },
            ownApp: nil,
            previews: PreviewAudioGate()
        )
    }

    var stopReasons: [String] { stops.withLock { $0 } }

    var piece: AudioSamples {
        AudioSamples(
            samples: Array(repeating: 0.2, count: 1_600),
            startedAt: clock.now,
            heardAt: clock.instant
        )
    }

    func at(_ seconds: Double) { clock.set(clock.wall(at: seconds)) }

    func leaveOut(_ apps: [ListedApp]) {
        let names = Set(apps.map(\.bundleID))
        excluded.withLock { $0 = names }
    }

    func start() async throws {
        try await input.start(
            onSamples: { _ in },
            onStop: { [stops] reason in stops.withLock { $0.append(reason) } }
        )
    }
}

@Suite(.timeLimit(.minutes(20))) struct SystemSoundGiveUpRegressionTests {
    @Test func aStartGivesUpOnAPrivacyCheckThatIsNeverAnswered() async throws {
        let rig = GiveUpRig()
        defer { rig.source.answerAll() }
        rig.source.lose(.listing)
        await #expect(throws: SurveyTimedOut.self) { try await rig.start() }

        rig.at(19)
        await #expect(throws: SurveyStillRunning.self) { try await rig.start() }

        rig.at(21)
        try? await rig.start()
        #expect(rig.source.count(.listing) == 2)
        #expect(rig.source.count(.start) == 1)
        await rig.input.stop()
    }

    @Test func aFinishedPrivacyCheckMakesTheNextWaitShortAgain() async throws {
        let rig = GiveUpRig()
        defer { rig.source.answerAll() }
        rig.source.lose(.listing)
        await #expect(throws: SurveyTimedOut.self) { try await rig.start() }
        rig.at(21)
        try await rig.start()

        rig.source.lose(.listing)
        await rig.input.refreshFilter()
        #expect(rig.stopReasons.isEmpty)
        rig.at(42)
        await rig.input.refreshFilter()
        #expect(rig.stopReasons == ["system audio capture did not respond"])
        await rig.input.stop()
    }

    @Test func aStartThatWorkedMakesTheNextWaitShortAgain() async throws {
        let rig = GiveUpRig()
        defer { rig.source.answerAll() }
        rig.source.lose(.start)
        await #expect(throws: SystemAudioNotResponding.self) { try await rig.start() }
        rig.at(21)
        try await rig.start()
        await rig.input.stop()

        rig.source.lose(.start)
        await #expect(throws: SystemAudioNotResponding.self) { try await rig.start() }
        rig.at(42)
        try? await rig.start()
        #expect(rig.source.count(.start) == 4)
        await rig.input.stop()
    }

    @Test func aPrivacyCheckLostAfterAnInterruptionIsGivenUpSooner() async throws {
        let rig = GiveUpRig()
        defer { rig.source.answerAll() }
        try await rig.start()
        rig.source.interrupt()
        await rig.input.stop()

        rig.source.lose(.listing)
        await #expect(throws: SurveyTimedOut.self) { try await rig.start() }
        rig.at(4)
        await #expect(throws: SurveyStillRunning.self) { try await rig.start() }
        rig.at(6)
        try? await rig.start()
        #expect(rig.source.count(.listing) == 3)
        #expect(rig.source.count(.start) == 2)
        await rig.input.stop()
    }

    @Test func aStartThatWasGivenUpIsAlsoStopped() async throws {
        let rig = GiveUpRig()
        defer { rig.source.answerAll() }
        rig.source.lose(.start)
        await #expect(throws: SystemAudioNotResponding.self) { try await rig.start() }

        rig.source.answerAll()
        while !Task.isCancelled,
            rig.input.lock.withLock({ rig.input.sourceCalls.anyOverdue })
        {
            try? await Task.sleep(for: .milliseconds(1))
        }
        #expect(rig.source.stoppedSessions == [1, 2])
    }

    @Test func filterChangesThatKeepFailingRestartEveryNewStream() async throws {
        let rig = GiveUpRig()
        defer { rig.source.answerAll() }
        rig.source.failUpdates()
        for _ in 0..<2 {
            rig.leaveOut([])
            try await rig.start()
            rig.leaveOut([browser])
            for _ in 0..<3 { await rig.input.refreshFilter() }
            await rig.input.stop()
        }
        let failed = "the system audio filter could not be updated"
        #expect(rig.stopReasons == [failed, failed])
    }

    @Test func aLateAnswerToAnOldFilterChangeLeavesTheNewerOneRunning() async throws {
        let rig = GiveUpRig()
        defer { rig.source.answerAll() }
        rig.source.lose(.update, times: 2)
        try await rig.start()
        rig.leaveOut([browser])
        let old = Task { await rig.input.refreshFilter() }
        await rig.source.waitUntilLost(.update, times: 1)
        await rig.input.stop()

        rig.leaveOut([])
        try await rig.start()
        rig.at(46)
        rig.leaveOut([browser])
        let newer = Task { await rig.input.refreshFilter() }
        await rig.source.waitUntilLost(.update, times: 2)
        rig.source.answerOldest(.update)
        await old.value
        await rig.input.stop()

        rig.leaveOut([])
        try await rig.start()
        rig.at(50)
        rig.leaveOut([browser])
        await rig.input.refreshFilter()
        #expect(rig.source.count(.update) == 2)

        await rig.input.stop()
        rig.source.answerAll()
        await newer.value
    }

    @Test func aNewStreamIsHeardAfterAnEarlierSwitchToASecondCapture() async throws {
        let rig = GiveUpRig()
        defer { rig.source.answerAll() }
        try await rig.start()
        rig.input.lock.withLock { rig.input.liveCapture = 1 }
        await rig.input.stop()

        try await rig.start()
        rig.source.push(rig.piece)
        #expect(rig.input.heldSeconds > 0)
        await rig.input.stop()
    }

    @Test func aReplacedCaptureAddsNoMoreSound() async throws {
        let rig = GiveUpRig()
        defer { rig.source.answerAll() }
        try await rig.start()
        let session = rig.input.lock.withLock { () -> Int in
            rig.input.liveCapture = 1
            return rig.input.session
        }
        rig.input.received(rig.piece, session: session, away: false, capture: 0)
        #expect(rig.input.heldSeconds == 0)
        rig.input.received(rig.piece, session: session, away: false, capture: 1)
        #expect(rig.input.heldSeconds > 0)
        await rig.input.stop()
    }
}
