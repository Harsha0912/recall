import Foundation
import RecallCore
import Testing

@testable import RecallAudio

private let call = ListedApp(processID: 10, bundleID: "com.example.call")
private let player = ListedApp(processID: 20, bundleID: "com.example.player")
private let callLevel: Float = 0.2
private let spareMark: Float = 0.1
private let perSecond = AudioChunk.transcriptionSampleRate

private final class StickingSource: SystemAudioSource, @unchecked Sendable {
    enum SpareBehavior {
        case opens
        case fails
        case waits
        case staysQuiet
    }

    private struct Capture {
        var filter: SystemAudioFilter
        var stuck = false
        var quiet = false
        var soundPieces = 0
        var onSamples: @Sendable (AudioSamples) -> Void
        var onStop: @Sendable (String) -> Void
    }

    private let lock = NSLock()
    private let clock: TestClock
    private var main: Capture?
    private var spare: Capture?
    private var filters: [SystemAudioFilter] = []
    private var behavior = SpareBehavior.opens
    private var spareOpenings = 0
    private var spareClosings = 0
    private var switches = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var holdsClosing = false
    private var beforeOpening: (@Sendable () -> Void)?
    private var duringSwitch: (@Sendable () -> Void)?
    private var closing: [CheckedContinuation<Void, Never>] = []

    init(clock: TestClock) { self.clock = clock }

    var startCount: Int { lock.withLock { filters.count } }

    var startFilters: [SystemAudioFilter] { lock.withLock { filters } }

    var spareCount: Int { lock.withLock { spareOpenings } }

    var closedSpares: Int { lock.withLock { spareClosings } }

    var switchCount: Int { lock.withLock { switches } }

    var openCaptures: Int { lock.withLock { [main, spare].compactMap { $0 }.count } }

    var isOpeningSpare: Bool { lock.withLock { !waiting.isEmpty } }

    var isListening: Bool { lock.withLock { spare.map { $0.soundPieces < 4 } ?? false } }

    var mainFilter: SystemAudioFilter? { lock.withLock { main?.filter } }

    var isClosingOld: Bool { lock.withLock { !closing.isEmpty } }

    func beforeNextOpening(_ action: @escaping @Sendable () -> Void) {
        lock.withLock { beforeOpening = action }
    }

    func duringNextSwitch(_ action: @escaping @Sendable () -> Void) {
        lock.withLock { duringSwitch = action }
    }

    func holdClosing() { lock.withLock { holdsClosing = true } }

    func finishClosing() {
        let resumed = lock.withLock {
            defer { closing = [] }
            return closing
        }
        resumed.forEach { $0.resume() }
    }

    func push(_ level: Float, at date: Date) {
        let send = lock.withLock { main?.onSamples }
        send?(
            AudioSamples(
                samples: Array(repeating: level, count: perSecond / 10),
                startedAt: date,
                heardAt: clock.heard(at: date)
            )
        )
    }

    var spareDelivery: (@Sendable (Float, Date) -> Void)? {
        guard let send = lock.withLock({ spare?.onSamples }) else { return nil }
        return { [clock] level, date in
            send(
                AudioSamples(
                    samples: Array(repeating: level, count: perSecond / 10),
                    startedAt: date,
                    heardAt: clock.heard(at: date)
                )
            )
        }
    }

    func setSpare(_ behavior: SpareBehavior) {
        lock.withLock { self.behavior = behavior }
    }

    func finishOpening() {
        let resumed = lock.withLock {
            defer { waiting = [] }
            return waiting
        }
        resumed.forEach { $0.resume() }
    }

    func permission() -> AudioPermission { .granted }

    func listedApps(session: Int) async throws -> [ListedApp] { [call, player] }

    func start(
        session: Int,
        filter: SystemAudioFilter,
        authorized: @escaping @Sendable () -> Bool,
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        lock.withLock {
            filters.append(filter)
            main = Capture(filter: filter, onSamples: onSamples, onStop: onStop)
        }
    }

    func openSpare(
        session: Int,
        filter: SystemAudioFilter,
        authorized: @escaping @Sendable () -> Bool,
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        let action = lock.withLock {
            defer { beforeOpening = nil }
            return beforeOpening
        }
        action?()
        guard authorized() else { throw CancellationError() }
        let (behavior, closings) = lock.withLock {
            spareOpenings += 1
            filters.append(filter)
            return (self.behavior, spareClosings)
        }
        if behavior == .fails { throw CocoaError(.featureUnsupported) }
        if behavior == .waits {
            await withCheckedContinuation { continuation in
                lock.withLock { waiting.append(continuation) }
            }
        }
        try lock.withLock {
            guard spareClosings == closings else { throw CancellationError() }
            spare = Capture(
                filter: filter,
                quiet: behavior == .staysQuiet,
                onSamples: onSamples,
                onStop: onStop
            )
        }
    }

    func switchToSpare(session: Int) -> Task<Void, Never>? {
        lock.withLock {
            guard main != nil, let spare else { return nil }
            duringSwitch?()
            duringSwitch = nil
            main = spare
            self.spare = nil
            switches += 1
            guard holdsClosing else { return Task {} }
            return Task {
                await withCheckedContinuation { continuation in
                    lock.withLock { closing.append(continuation) }
                }
            }
        }
    }

    func closeSpare() async {
        lock.withLock {
            spareClosings += 1
            spare = nil
        }
    }

    func update(session: Int, filter: SystemAudioFilter) async throws {
        lock.withLock { main?.filter = filter }
    }

    func stop(session: Int) async {
        lock.withLock { main = nil }
    }

    func setStuck(_ stuck: Bool) {
        lock.withLock { main?.stuck = stuck }
    }

    func failSpare() {
        lock.withLock { spare }?.onStop("the second capture broke")
    }

    func failMain() {
        let failed = lock.withLock {
            defer { main = nil }
            return main
        }
        failed?.onStop("the capture broke")
    }

    func play(_ sounds: [Int32: Float], from start: Date, seconds: Double) {
        for index in 0..<Int((seconds * 10).rounded()) {
            let date = start.addingTimeInterval(Double(index) / 10)
            let deliveries = lock.withLock {
                () -> [(level: Float, send: @Sendable (AudioSamples) -> Void)] in
                var list: [(level: Float, send: @Sendable (AudioSamples) -> Void)] = []
                if let main {
                    let level = main.stuck ? 0 : Self.level(of: sounds, through: main.filter)
                    list.append((level, main.onSamples))
                }
                if let spare, !spare.quiet {
                    let level = Self.level(of: sounds, through: spare.filter)
                    if level != 0 { self.spare?.soundPieces += 1 }
                    list.append((level == 0 ? 0 : level + spareMark, spare.onSamples))
                }
                return list
            }
            for (level, send) in deliveries {
                send(
                    AudioSamples(
                        samples: Array(repeating: level, count: perSecond / 10),
                        startedAt: date,
                        heardAt: clock.heard(at: date)
                    )
                )
            }
        }
    }

    private static func level(
        of sounds: [Int32: Float],
        through filter: SystemAudioFilter
    ) -> Float {
        sounds.reduce(0) { total, sound in
            let heard =
                switch filter {
                case .hearingNothing: false
                case .only(let app): app.processID == sound.key
                case .leavingOut(let excluded): !excluded.contains(sound.key)
                }
            return heard ? total + sound.value : total
        }
    }
}

private final class Conditions: @unchecked Sendable {
    private let lock = NSLock()
    private var paused = false
    private var away = false
    private var epoch = 0

    var control: RecordingState {
        lock.withLock { RecordingState(paused: paused, callMode: true) }
    }
    var isAway: Bool { lock.withLock { away } }
    var audioEpoch: Int { lock.withLock { epoch } }

    func pause() { lock.withLock { paused = true } }
    func leave() { lock.withLock { away = true } }
    func comeBack() { lock.withLock { away = false } }
    func sleep() { lock.withLock { epoch += 1 } }
}

private enum Interruption: CaseIterable {
    case pause
    case lock
    case sleep
    case delete
    case exclusion
    case privateWindow
    case failedCheck
}

private struct StuckRig {
    let clock: TestClock
    let source: StickingSource
    let input: SystemAudioInput
    let watch: FakeOutputWatch
    let survey = FakeSurvey(AudioSilence(bundleIDs: [player.bundleID]))
    let conditions = Conditions()
    let sourceTimer = TestTimer()
    let listenTimer = TestTimer()
    let surveyTimer = TestTimer()
    let handler = CollectingHandler()
    let windowEvents = FakeWindowEvents()
    let recorder: AudioRecorder

    init(playing: [ListedApp]) async throws {
        let clock = TestClock(Date(timeIntervalSinceReferenceDate: 800_000_000))
        let source = StickingSource(clock: clock)
        let watch = FakeOutputWatch(
            playing.enumerated().map { index, app in
                AudioProcess(
                    objectID: UInt32(index + 1),
                    processID: app.processID,
                    bundleID: app.bundleID,
                    isRunningOutput: true
                )
            }
        )
        let (survey, conditions) = (survey, conditions)
        let (sourceTimer, listenTimer, surveyTimer) = (sourceTimer, listenTimer, surveyTimer)
        let input = SystemAudioInput(
            silencedApps: { await survey.answer() },
            source: source,
            audioEpoch: { conditions.audioEpoch },
            savedControl: { conditions.control },
            windowEvents: windowEvents,
            runningApps: { [call, player] },
            now: { clock.instant },
            refreshInterval: nil,
            deadline: SurveyDeadline(sleep: { _ in await surveyTimer.wait() }),
            sourceDeadline: SurveyDeadline(sleep: { _ in await sourceTimer.wait() }),
            listenDeadline: SurveyDeadline(sleep: { _ in await listenTimer.wait() }),
            outputWatch: watch,
            ledger: AudioHoldLedger(write: { _ in }),
            ownApp: nil
        )
        let context = try makeTestContext()
        recorder = AudioRecorder(
            context: context,
            chunkHandler: handler,
            inputs: [.system: input],
            options: AudioRecorderOptions(streams: [.system], keepsSilence: true),
            timing: .fast,
            workFolder: context.dataDirectory.appendingPathComponent("work"),
            watchesSleep: false,
            isAway: { conditions.isAway },
            now: { clock.instant }
        )
        self.clock = clock
        self.source = source
        self.input = input
        self.watch = watch
        try await recorder.start()
        await recorder.apply(RecordingState(callMode: true))
    }

    var isTrying: Bool { input.lock.withLock { input.spare != nil } }

    func playOnly(_ sounds: [Int32: Float], from start: Int, until end: Int) {
        source.play(
            sounds,
            from: clock.wall(at: Double(start)),
            seconds: Double(end - start)
        )
        clock.set(clock.wall(at: Double(end)))
    }

    func play(_ sounds: [Int32: Float], from start: Int, until end: Int) async {
        for second in stride(from: start, to: end, by: 2) {
            playOnly(sounds, from: second, until: second + 2)
            await input.refreshFilter()
            #expect(await settled())
        }
    }

    func settled() async -> Bool {
        await eventually(within: 20) {
            !isTrying || source.isListening || source.isOpeningSpare
        }
    }

    func tryEnded() async -> Bool {
        await eventually(within: 20) { !isTrying }
    }

    func getStuckAndTry() async {
        await play([call.processID: callLevel], from: 0, until: 6)
        source.setStuck(true)
        await play([call.processID: callLevel], from: 6, until: 14)
    }

    func interrupt(_ interruption: Interruption) async {
        switch interruption {
        case .pause: conditions.pause()
        case .lock: conditions.leave()
        case .sleep: conditions.sleep()
        case .delete: await recorder.discardBuffered()
        case .exclusion:
            survey.set(AudioSilence(bundleIDs: [player.bundleID, call.bundleID]))
            await input.refreshFilter()
        case .privateWindow:
            survey.set(
                AudioSilence(bundleIDs: [], everything: true, reason: "a private window is open")
            )
            await input.refreshFilter()
        case .failedCheck:
            survey.hang()
            surveyTimer.setFiresAtOnce(true)
            surveyTimer.releaseAll()
            await input.refreshFilter()
        }
    }

    func hearOldThenNewSound(afterPauseFrom start: Int) async {
        let start = Double(start)
        clock.set(clock.wall(at: start + 3))
        for step in 6..<30 {
            source.push(0.7, at: clock.wall(at: start + Double(step) / 10))
        }
        clock.set(clock.wall(at: start + 5))
        for step in 31..<50 {
            source.push(0.8, at: clock.wall(at: start + Double(step) / 10))
        }
        await play([call.processID: callLevel], from: Int(start) + 5, until: Int(start) + 9)
    }

    func savedSeconds(of level: Float) async -> Double {
        await recorder.stop()
        await recorder.waitForChunkHandler()
        return seconds(of: level)
    }

    func seconds(of level: Float) -> Double {
        let samples = handler.chunks.reduce(0) { total, chunk in
            total + chunk.samples.filter { abs($0 - level) < 0.0001 }.count
        }
        return Double(samples) / Double(perSecond)
    }
}

@Test func soundComesBackWhenARunningCaptureDeliversOnlyZeros() async throws {
    let rig = try await StuckRig(playing: [call])
    await rig.play([call.processID: callLevel], from: 0, until: 6)
    rig.source.setStuck(true)

    await rig.play([call.processID: callLevel], from: 6, until: 36)

    #expect(rig.source.startCount >= 2)
    #expect(rig.source.startFilters.allSatisfy { $0 == .leavingOut([player.processID]) })
    let saved = await rig.savedSeconds(of: callLevel)
    #expect(saved >= 20)
    #expect(saved <= 36)
}

@Test func zerosOpenNoNewCaptureWhileNothingPlays() async throws {
    let rig = try await StuckRig(playing: [])

    await rig.play([:], from: 0, until: 60)

    #expect(rig.source.startCount == 1)
    #expect(await rig.savedSeconds(of: callLevel) == 0)
}

@Test func zerosOpenNoNewCaptureWhileOnlyAnExcludedAppPlays() async throws {
    let rig = try await StuckRig(playing: [player])

    await rig.play([player.processID: 0.5], from: 0, until: 60)

    #expect(rig.source.startCount == 1)
    #expect(await rig.savedSeconds(of: 0.5) == 0)
}

@Test func theSwitchKeepsTheTimesAndSavesNothingTwice() async throws {
    let rig = try await StuckRig(playing: [call])
    await rig.getStuckAndTry()
    await rig.play([call.processID: callLevel], from: 14, until: 40)

    #expect(rig.source.switchCount == 1)
    #expect(rig.source.openCaptures == 1)
    #expect(await rig.savedSeconds(of: callLevel + spareMark) <= 0.1)
    let chunks = rig.handler.chunks.sorted { $0.startedAt < $1.startedAt }
    for (chunk, next) in zip(chunks, chunks.dropFirst()) {
        let seconds = Double(chunk.samples.count) / Double(perSecond)
        #expect(chunk.startedAt.addingTimeInterval(seconds) <= next.startedAt + 0.001)
    }
    for chunk in chunks {
        let second = chunk.startedAt.timeIntervalSince(rig.clock.wall(at: 0))
        let heard = chunk.samples.enumerated().filter { abs($0.element - callLevel) < 0.0001 }
        for (index, _) in heard {
            let at = second + Double(index) / Double(perSecond)
            #expect(at < 6.001 || at > 8)
        }
    }
    #expect(rig.seconds(of: callLevel) >= 28)
    #expect(rig.seconds(of: callLevel) <= 36)
}

@Test(arguments: Interruption.allCases)
private func anInterruptionWhileListeningKeepsTheSecondCaptureOut(
    _ interruption: Interruption
) async throws {
    let rig = try await StuckRig(playing: [call])
    await rig.getStuckAndTry()
    try #require(await eventually(within: 20) { rig.source.isListening })

    await rig.interrupt(interruption)
    rig.playOnly([call.processID: callLevel], from: 14, until: 16)

    #expect(await rig.tryEnded())
    #expect(rig.source.switchCount == 0)
    #expect(rig.source.closedSpares == 1)
    #expect(rig.source.openCaptures <= 1)
    if interruption == .exclusion || interruption == .privateWindow {
        #expect(rig.source.mainFilter != .leavingOut([player.processID]))
    }
    #expect(await rig.savedSeconds(of: callLevel + spareMark) == 0)
    #expect(rig.seconds(of: callLevel) <= 6)
    #expect(rig.source.openCaptures == 0)
}

@Test(arguments: Interruption.allCases)
private func anInterruptionWhileOpeningKeepsTheSecondCaptureOut(
    _ interruption: Interruption
) async throws {
    let rig = try await StuckRig(playing: [call])
    rig.source.setSpare(.waits)
    await rig.getStuckAndTry()
    try #require(await eventually(within: 20) { rig.source.isOpeningSpare })

    await rig.interrupt(interruption)
    rig.source.finishOpening()
    _ = await eventually(within: 20) { rig.source.isListening || !rig.isTrying }
    rig.playOnly([call.processID: callLevel], from: 14, until: 16)

    #expect(await rig.tryEnded())
    #expect(rig.source.switchCount == 0)
    #expect(await rig.savedSeconds(of: callLevel + spareMark) == 0)
    #expect(rig.source.openCaptures == 0)
}

@Test func stoppingClosesBothCaptures() async throws {
    let rig = try await StuckRig(playing: [call])
    await rig.getStuckAndTry()
    try #require(await eventually(within: 20) { rig.source.isListening })
    #expect(rig.source.openCaptures == 2)

    await rig.recorder.stop()

    #expect(rig.source.openCaptures == 0)
    #expect(!rig.isTrying)
    #expect(!rig.input.isStillClosing)
}

@Test func anAppThatReallyPlaysSilenceOpensFewCaptures() async throws {
    let rig = try await StuckRig(playing: [call])

    for second in stride(from: 0, to: 600, by: 2) {
        rig.playOnly([:], from: second, until: second + 2)
        rig.listenTimer.releaseAll()
        await rig.input.refreshFilter()
        #expect(await rig.settled())
    }

    #expect(rig.source.spareCount >= 3)
    #expect(rig.source.spareCount <= 5)
    #expect(rig.source.switchCount == 0)
    #expect(rig.input.savingNothing() == nil)
    #expect(rig.input.statusNote() == SystemAudioInput.onlySilence)
    await rig.recorder.stop()
}

@Test func aSecondCaptureThatHangsLeavesTheFirstAlone() async throws {
    let rig = try await StuckRig(playing: [call])
    rig.source.setSpare(.waits)
    await rig.getStuckAndTry()
    try #require(rig.source.isOpeningSpare)

    #expect(
        await eventually(within: 20) {
            rig.sourceTimer.releaseAll()
            return rig.input.savingNothing() != nil
        }
    )
    #expect(rig.input.savingNothing() == SystemAudioInput.soundMissing)
    await rig.play([call.processID: callLevel], from: 14, until: 80)
    #expect(rig.source.spareCount == 1)

    rig.source.setStuck(false)
    await rig.play([call.processID: callLevel], from: 80, until: 90)
    #expect(rig.input.savingNothing() == nil)

    rig.sourceTimer.setFiresAtOnce(true)
    rig.sourceTimer.releaseAll()
    await rig.recorder.stop()
    #expect(rig.input.isStillClosing)
    await rig.recorder.waitForChunkHandler()
    #expect(rig.seconds(of: callLevel) >= 14)

    rig.source.finishOpening()
    #expect(await rig.tryEnded())
    #expect(!rig.input.isStillClosing)
    #expect(rig.source.openCaptures == 0)
}

@Test func aSecondCaptureThatFailsIsTriedAgainLater() async throws {
    let rig = try await StuckRig(playing: [call])
    rig.source.setSpare(.fails)
    await rig.getStuckAndTry()
    #expect(await rig.tryEnded())
    #expect(rig.source.spareCount == 1)
    #expect(rig.input.savingNothing() == SystemAudioInput.soundMissing)

    rig.source.setSpare(.opens)
    await rig.play([call.processID: callLevel], from: 14, until: 34)
    #expect(rig.source.spareCount == 1)
    await rig.play([call.processID: callLevel], from: 34, until: 60)

    #expect(rig.source.switchCount == 1)
    #expect(rig.input.savingNothing() == nil)
    #expect(rig.input.statusNote() == nil)
    #expect(await rig.savedSeconds(of: callLevel) >= 18)
}

@Test func aSecondCaptureWithoutAnySamplesIsClosed() async throws {
    let rig = try await StuckRig(playing: [call])
    rig.source.setSpare(.staysQuiet)
    await rig.getStuckAndTry()
    try #require(rig.source.isListening)

    #expect(
        await eventually(within: 20) {
            rig.listenTimer.releaseAll()
            return !rig.isTrying
        }
    )
    #expect(rig.source.switchCount == 0)
    #expect(rig.source.openCaptures == 1)
    #expect(rig.input.savingNothing() == SystemAudioInput.soundMissing)
    await rig.recorder.stop()
}

@Test func aSecondCaptureThatBreaksLeavesTheFirstRunning() async throws {
    let rig = try await StuckRig(playing: [call])
    rig.source.setSpare(.staysQuiet)
    await rig.getStuckAndTry()
    try #require(rig.source.isListening)

    rig.source.failSpare()

    #expect(await rig.tryEnded())
    rig.source.setStuck(false)
    await rig.play([call.processID: callLevel], from: 14, until: 22)
    #expect(rig.source.startCount == 2)
    #expect(await rig.savedSeconds(of: callLevel) >= 12)
}

@Test func theFirstCaptureStaysWhenItHearsSoundAgain() async throws {
    let rig = try await StuckRig(playing: [call])
    rig.source.setSpare(.staysQuiet)
    await rig.getStuckAndTry()
    try #require(rig.source.isListening)

    rig.source.setStuck(false)
    await rig.play([call.processID: callLevel], from: 14, until: 22)

    #expect(await rig.tryEnded())
    #expect(rig.source.switchCount == 0)
    #expect(await rig.savedSeconds(of: callLevel) >= 12)
}

@Test func theNewCaptureFollowsLaterExclusions() async throws {
    let rig = try await StuckRig(playing: [call])
    await rig.getStuckAndTry()
    await rig.play([call.processID: callLevel], from: 14, until: 22)
    try #require(rig.source.switchCount == 1)

    await rig.interrupt(.exclusion)
    await rig.play([call.processID: 0.7], from: 22, until: 32)

    #expect(await rig.savedSeconds(of: 0.7) == 0)
}

@Test func recordingRestartsWhenTheNewCaptureBreaks() async throws {
    let rig = try await StuckRig(playing: [call])
    await rig.getStuckAndTry()
    await rig.play([call.processID: callLevel], from: 14, until: 22)
    try #require(rig.source.switchCount == 1)
    let starts = rig.source.startCount

    rig.source.failMain()

    #expect(await eventually(within: 20) { rig.source.startCount == starts + 1 })
    await rig.recorder.stop()
    #expect(rig.source.openCaptures == 0)
}

@Test(arguments: [false, true])
func pausingClosesBothCaptures(whileOpening: Bool) async throws {
    let rig = try await StuckRig(playing: [call])
    if whileOpening { rig.source.setSpare(.waits) }
    await rig.getStuckAndTry()
    try #require(whileOpening ? rig.source.isOpeningSpare : rig.source.openCaptures == 2)

    rig.conditions.pause()
    let pausing = Task {
        await rig.recorder.apply(RecordingState(paused: true, callMode: true))
    }
    _ = await eventually(within: 20) { rig.source.mainFilter == nil }
    rig.source.finishOpening()
    await pausing.value

    #expect(rig.source.openCaptures == 0)
    #expect(rig.source.switchCount == 0)
    #expect(!rig.input.isStillClosing)
    await rig.recorder.stop()
}

@Test(arguments: [false, true])
func noSecondCaptureOpensAfterAnUnsureCheck(windowChanged: Bool) async throws {
    let rig = try await StuckRig(playing: [call])
    await rig.play([call.processID: callLevel], from: 0, until: 6)
    rig.source.setStuck(true)
    await rig.play([call.processID: callLevel], from: 6, until: 12)
    #expect(rig.source.spareCount == 0)
    rig.playOnly([call.processID: callLevel], from: 12, until: 14)

    if windowChanged {
        rig.survey.onNextAnswer {
            rig.clock.set(rig.clock.wall(at: 14.2))
            rig.windowEvents.fire()
        }
        await rig.input.refreshFilter()
    } else {
        await rig.interrupt(.failedCheck)
    }

    #expect(rig.source.spareCount == 0)
    #expect(!rig.isTrying)
    if windowChanged {
        rig.clock.set(rig.clock.wall(at: 16))
        await rig.input.refreshFilter()
        #expect(await eventually(within: 20) { rig.source.spareCount == 1 })
    }
    await rig.recorder.stop()
    #expect(rig.source.openCaptures == 0)
}

@Test func soundFromAPauseOnlyTheSecondCaptureNoticedIsLeftOut() async throws {
    let rig = try await StuckRig(playing: [call])
    await rig.getStuckAndTry()
    let second = try #require(rig.source.spareDelivery)

    rig.conditions.leave()
    second(0.5, rig.clock.wall(at: 14.5))
    rig.conditions.comeBack()
    await rig.hearOldThenNewSound(afterPauseFrom: 14)

    #expect(await rig.savedSeconds(of: 0.8) >= 1.5)
    #expect(rig.seconds(of: 0.7) == 0)
    #expect(rig.seconds(of: 0.5) == 0)
}

@Test func afterTheSwitchSoundFromAPauseIsLeftOut() async throws {
    let rig = try await StuckRig(playing: [call])
    await rig.getStuckAndTry()
    await rig.play([call.processID: callLevel], from: 14, until: 40)
    try #require(rig.source.switchCount == 1)

    rig.conditions.leave()
    rig.source.push(0.5, at: rig.clock.wall(at: 40.5))
    rig.conditions.comeBack()
    await rig.hearOldThenNewSound(afterPauseFrom: 40)

    #expect(await rig.savedSeconds(of: 0.8) >= 1.5)
    #expect(rig.seconds(of: 0.7) == 0)
    #expect(rig.seconds(of: 0.5) == 0)
}

@Test func aPieceFromBeforeTheSwitchIsLeftOut() async throws {
    let rig = try await StuckRig(playing: [call])
    await rig.getStuckAndTry()
    rig.source.play([call.processID: callLevel], from: rig.clock.wall(at: 14), seconds: 0.3)
    #expect(await rig.tryEnded())
    try #require(rig.source.switchCount == 1)

    rig.source.push(0.6, at: rig.clock.wall(at: 13.9))
    rig.clock.set(rig.clock.wall(at: 16))
    await rig.input.refreshFilter()
    await rig.play([call.processID: callLevel], from: 16, until: 22)

    #expect(await rig.savedSeconds(of: 0.6) == 0)
    #expect(rig.seconds(of: callLevel) >= 11)
}

@Test func anOldCaptureThatDoesNotCloseLeavesTheNewOneRecording() async throws {
    let rig = try await StuckRig(playing: [call])
    rig.source.holdClosing()
    await rig.getStuckAndTry()
    rig.playOnly([call.processID: callLevel], from: 14, until: 16)
    try #require(await eventually(within: 20) { rig.source.isClosingOld })
    for second in stride(from: 16, to: 26, by: 2) {
        rig.playOnly([call.processID: callLevel], from: second, until: second + 2)
        await rig.input.refreshFilter()
    }
    #expect(rig.input.savingNothing() == nil)

    rig.sourceTimer.setFiresAtOnce(true)
    rig.sourceTimer.releaseAll()
    let saved = await rig.savedSeconds(of: callLevel)
    #expect(saved >= 12)
    #expect(rig.input.isStillClosing)
    #expect(await eventually(within: 20) { rig.source.openCaptures == 0 })

    rig.source.finishClosing()
    #expect(await rig.tryEnded())
    #expect(!rig.input.isStillClosing)
}

@Test func aPauseWhileTheOldCaptureClosesSavesNothingMore() async throws {
    let rig = try await StuckRig(playing: [call])
    rig.source.holdClosing()
    await rig.getStuckAndTry()
    rig.playOnly([call.processID: callLevel], from: 14, until: 16)
    try #require(await eventually(within: 20) { rig.source.isClosingOld })

    rig.conditions.pause()
    rig.playOnly([call.processID: 0.7], from: 16, until: 18)
    let pausing = Task {
        await rig.recorder.apply(RecordingState(paused: true, callMode: true))
    }
    #expect(await eventually(within: 20) { rig.source.openCaptures == 0 })
    #expect(!rig.input.isStillClosing)
    #expect(await rig.recorder.statusLine().hasPrefix("system still closing"))

    rig.sourceTimer.setFiresAtOnce(true)
    rig.sourceTimer.releaseAll()
    await pausing.value
    #expect(rig.input.isStillClosing)
    #expect(await rig.recorder.statusLine().hasPrefix("system not answering"))

    rig.source.finishClosing()
    #expect(await rig.tryEnded())
    #expect(!rig.input.isStillClosing)
    #expect(await rig.recorder.statusLine().hasPrefix("system off"))
    #expect(await rig.savedSeconds(of: 0.7) == 0)
}

@Test func aSlowOpeningThatWasEndedIsNotAFailure() async throws {
    let rig = try await StuckRig(playing: [call])
    rig.source.setSpare(.waits)
    await rig.getStuckAndTry()
    try #require(rig.source.isOpeningSpare)

    rig.source.setStuck(false)
    rig.playOnly([call.processID: callLevel], from: 14, until: 16)
    #expect(rig.input.lock.withLock { rig.input.spare?.hasEnded == true })
    rig.source.setStuck(true)
    rig.playOnly([call.processID: callLevel], from: 16, until: 24)
    await rig.input.refreshFilter()
    #expect(
        await eventually(within: 20) {
            rig.sourceTimer.releaseAll()
            return rig.input.lock.withLock { !rig.input.stuck.isTrying }
        }
    )
    rig.source.finishOpening()
    #expect(await rig.tryEnded())
    #expect(rig.input.lock.withLock { rig.input.stuck.isSuspect })
    #expect(rig.input.savingNothing() == nil)
    #expect(rig.source.switchCount == 0)
    await rig.recorder.stop()
    #expect(rig.source.openCaptures == 0)
}

@Test func aDeleteWhileTheOldCaptureClosesKeepsTheNewOneRecording() async throws {
    let rig = try await StuckRig(playing: [call])
    rig.source.holdClosing()
    await rig.getStuckAndTry()
    rig.playOnly([call.processID: callLevel], from: 14, until: 16)
    try #require(await eventually(within: 20) { rig.source.isClosingOld })
    rig.playOnly([call.processID: 0.7], from: 16, until: 18)

    await rig.recorder.discardBuffered()
    for second in stride(from: 18, to: 26, by: 2) {
        rig.playOnly([call.processID: callLevel], from: second, until: second + 2)
        await rig.input.refreshFilter()
    }
    #expect(rig.source.switchCount == 1)
    rig.source.finishClosing()
    #expect(await rig.tryEnded())

    #expect(await rig.savedSeconds(of: callLevel) >= 4)
    #expect(rig.seconds(of: 0.7) == 0)
    #expect(rig.source.openCaptures == 0)
}

@Test func aStuckMeetingCaptureIsReplaced() async throws {
    let clock = TestClock(Date(timeIntervalSinceReferenceDate: 800_000_000))
    let source = StickingSource(clock: clock)
    let watch = FakeOutputWatch([
        AudioProcess(
            objectID: 1,
            processID: call.processID,
            bundleID: call.bundleID,
            isRunningOutput: true
        )
    ])
    watch.setReadable(false)
    let input = SystemAudioInput(
        silencedApps: { AudioSilence(bundleIDs: []) },
        source: source,
        runningApps: { [call, player] },
        now: { clock.instant },
        refreshInterval: nil,
        listenDeadline: SurveyDeadline(timeout: .seconds(60)),
        outputWatch: watch,
        ledger: AudioHoldLedger(write: { _ in }),
        ownApp: nil
    )
    input.meeting.useManual(false)
    input.meeting.renew(call)
    try await input.start(onSamples: { _ in }, onStop: { _ in })
    watch.setReadable(true)
    source.setStuck(true)

    for second in stride(from: 0, to: 12, by: 2) {
        source.play(
            [call.processID: callLevel, player.processID: 0.5],
            from: clock.wall(at: Double(second)),
            seconds: 2
        )
        clock.set(clock.wall(at: Double(second + 2)))
        input.meeting.renew(call)
        await input.refreshFilter()
        _ = await eventually(within: 20) {
            input.lock.withLock {
                !input.stuck.isReading && (source.isListening || input.spare == nil)
            }
        }
    }

    #expect(source.switchCount == 1)
    #expect(source.startFilters == [.only(call), .only(call)])
    #expect(source.mainFilter == .only(call))
    await input.stop()
    #expect(source.openCaptures == 0)
}

@Test func theStatusKeepsBothWarnings() async throws {
    let rig = try await StuckRig(playing: [call])
    rig.source.setSpare(.fails)
    await rig.getStuckAndTry()
    #expect(await rig.tryEnded())

    rig.input.lock.withLock { rig.input.note = "another note" }

    #expect(rig.input.statusNote() == "another note; " + SystemAudioInput.onlySilence)
    await rig.recorder.stop()
}

@Test func aWindowChangeBeforeTheOpeningStopsIt() async throws {
    let rig = try await StuckRig(playing: [call])
    let (clock, windowEvents) = (rig.clock, rig.windowEvents)
    rig.source.beforeNextOpening {
        clock.set(clock.now.addingTimeInterval(0.1))
        windowEvents.fire()
    }

    await rig.getStuckAndTry()

    #expect(await rig.tryEnded())
    #expect(rig.source.spareCount == 0)
    #expect(rig.input.savingNothing() == nil)
    await rig.recorder.stop()
}

@Test(arguments: [true, false])
func aPrivateWindowJustBeforeTheSwitchKeepsItsSoundOut(staysOpen: Bool) async throws {
    let rig = try await StuckRig(playing: [call])
    await rig.getStuckAndTry()
    try #require(rig.source.isListening)

    rig.windowEvents.fire()
    if staysOpen {
        rig.survey.set(
            AudioSilence(bundleIDs: [], everything: true, reason: "a private window is open")
        )
    }
    rig.source.play([call.processID: callLevel], from: rig.clock.wall(at: 14), seconds: 0.4)
    #expect(await eventually(within: 20) { rig.source.switchCount == 1 })
    rig.source.play([call.processID: 0.7], from: rig.clock.wall(at: 14.4), seconds: 1.6)
    rig.clock.set(rig.clock.wall(at: 16))
    await rig.input.refreshFilter()
    await rig.play([call.processID: callLevel], from: 16, until: 22)

    #expect(await rig.savedSeconds(of: 0.7) == 0)
    #expect(rig.seconds(of: callLevel) <= (staysOpen ? 6 : 12))
}

@Test func aPauseDuringTheSwitchSavesNothingMore() async throws {
    let rig = try await StuckRig(playing: [call])
    let conditions = rig.conditions
    rig.source.duringNextSwitch { conditions.pause() }
    await rig.getStuckAndTry()

    rig.playOnly([call.processID: callLevel], from: 14, until: 15)
    #expect(await eventually(within: 20) { rig.source.switchCount == 1 })
    rig.playOnly([call.processID: 0.7], from: 15, until: 18)
    await rig.input.refreshFilter()
    await rig.recorder.apply(RecordingState(paused: true, callMode: true))

    #expect(rig.source.openCaptures == 0)
    #expect(await rig.savedSeconds(of: 0.7) == 0)
}

private final class HangingWatch: AudioOutputWatch, @unchecked Sendable {
    private let lock = NSLock()
    private let gate = DispatchSemaphore(value: 0)
    private var hangs = false
    private var waiting = 0
    private var list: [AudioProcess] = []

    var isWaiting: Bool { waitingCount > 0 }

    var waitingCount: Int { lock.withLock { waiting } }

    func start(onChange: @escaping @Sendable (AudioOutputEvent) -> Void) -> Bool { true }

    func stop() {}

    func hang() { lock.withLock { hangs = true } }

    func hangNoLonger() { lock.withLock { hangs = false } }

    func set(_ list: [AudioProcess]) { lock.withLock { self.list = list } }

    func answer() {
        let count = lock.withLock {
            hangs = false
            defer { waiting = 0 }
            return waiting
        }
        for _ in 0..<count { gate.signal() }
    }

    func processes() -> [AudioProcess]? {
        let waits = lock.withLock {
            if hangs { waiting += 1 }
            return hangs
        }
        if waits { gate.wait() }
        return lock.withLock { list }
    }
}

@Test func aProcessListThatHangsInAMeetingDoesNotStopIt() async throws {
    let clock = TestClock(Date(timeIntervalSinceReferenceDate: 800_000_000))
    let source = StickingSource(clock: clock)
    let watch = HangingWatch()
    let timer = TestTimer()
    let input = SystemAudioInput(
        silencedApps: { AudioSilence(bundleIDs: []) },
        source: source,
        runningApps: { [call, player] },
        now: { clock.instant },
        refreshInterval: nil,
        deadline: SurveyDeadline(sleep: { _ in await timer.wait() }),
        outputWatch: watch,
        ledger: AudioHoldLedger(write: { _ in }),
        ownApp: nil
    )
    input.meeting.useManual(false)
    input.meeting.renew(call)
    let reasons = StopReasons()
    let heard = HeardSeconds()
    try await input.start(onSamples: { heard.add($0) }, onStop: { reasons.add($0) })
    defer { watch.answer() }
    source.play([:], from: clock.wall(at: 0), seconds: 1)
    clock.set(clock.wall(at: 1))
    watch.hang()

    for second in 1..<4 {
        let isDone = Flag()
        let check = Task {
            await input.refreshFilter()
            isDone.set()
        }
        #expect(await eventually(within: 20) { watch.isWaiting && isDone.isSet })
        if !isDone.isSet { watch.answer() }
        await check.value
        source.play(
            second < 3 ? [:] : [call.processID: callLevel],
            from: clock.wall(at: Double(second)),
            seconds: 1
        )
        clock.set(clock.wall(at: Double(second + 1)))
        input.meeting.renew(call)
    }
    #expect(watch.waitingCount == 1)
    await input.refreshFilter()

    #expect(reasons.all.isEmpty)
    #expect(heard.seconds > 0.5)
    watch.answer()
    #expect(await eventually(within: 20) { !input.lock.withLock { input.stuck.isReading } })
    await input.stop()
    #expect(source.openCaptures == 0)
}

private struct SlowListMeeting {
    let clock = TestClock(Date(timeIntervalSinceReferenceDate: 800_000_000))
    let source: StickingSource
    let watch = HangingWatch()
    let input: SystemAudioInput

    init() async throws {
        let clock = clock
        source = StickingSource(clock: clock)
        input = SystemAudioInput(
            silencedApps: { AudioSilence(bundleIDs: []) },
            source: source,
            runningApps: { [call, player] },
            now: { clock.instant },
            refreshInterval: nil,
            listenDeadline: SurveyDeadline(timeout: .seconds(60)),
            outputWatch: watch,
            ledger: AudioHoldLedger(write: { _ in }),
            ownApp: nil
        )
        input.meeting.useManual(false)
        try await begin()
    }

    var isReading: Bool { input.lock.withLock { input.stuck.isReading } }

    func begin() async throws {
        input.meeting.renew(call)
        try await input.start(onSamples: { _ in }, onStop: { _ in })
        source.setStuck(true)
    }

    func hearZeros(from start: Int, until end: Int, whileReading: Bool = false) async {
        for second in stride(from: start, to: end, by: 2) {
            source.play(
                [call.processID: callLevel],
                from: clock.wall(at: Double(second)),
                seconds: 2
            )
            clock.set(clock.wall(at: Double(second + 2)))
            input.meeting.renew(call)
            await input.refreshFilter()
            guard !whileReading else { continue }
            #expect(
                await eventually(within: 20) {
                    !isReading
                        && (source.isListening || input.lock.withLock { input.spare == nil })
                }
            )
        }
    }

    func answerThatTheCallPlays() async {
        watch.set([
            AudioProcess(
                objectID: 1,
                processID: call.processID,
                bundleID: call.bundleID,
                isRunningOutput: true
            )
        ])
        watch.answer()
        #expect(await eventually(within: 20) { !isReading })
    }
}

@Test func aSlowProcessListOnlyDelaysTheTryInAMeeting() async throws {
    let meeting = try await SlowListMeeting()
    defer { meeting.watch.answer() }
    meeting.watch.hang()
    await meeting.hearZeros(from: 0, until: 8, whileReading: true)
    #expect(await eventually(within: 20) { meeting.watch.isWaiting })
    #expect(meeting.watch.waitingCount == 1)
    #expect(meeting.source.spareCount == 0)

    await meeting.answerThatTheCallPlays()
    await meeting.hearZeros(from: 8, until: 20)

    #expect(meeting.source.switchCount == 1)
    #expect(meeting.source.mainFilter == .only(call))
    await meeting.input.stop()
    #expect(meeting.source.openCaptures == 0)
}

@Test func aProcessListFromAnEarlierMeetingOpensNothing() async throws {
    let meeting = try await SlowListMeeting()
    defer { meeting.watch.answer() }
    meeting.watch.hang()
    await meeting.hearZeros(from: 0, until: 8, whileReading: true)
    #expect(await eventually(within: 20) { meeting.watch.isWaiting })
    meeting.watch.hangNoLonger()
    await meeting.input.stop()

    try await meeting.begin()
    await meeting.hearZeros(from: 8, until: 16, whileReading: true)
    await meeting.answerThatTheCallPlays()
    #expect(meeting.source.spareCount == 0)
    #expect(meeting.input.lock.withLock { meeting.input.history.playing.isEmpty })

    await meeting.hearZeros(from: 16, until: 28)
    #expect(meeting.source.switchCount == 1)
    await meeting.input.stop()
    #expect(meeting.source.openCaptures == 0)
}

private final class HeardSeconds: @unchecked Sendable {
    private let lock = NSLock()
    private var total = 0.0

    var seconds: Double { lock.withLock { total } }

    func add(_ piece: AudioSamples) {
        guard piece.samples.contains(where: { $0 != 0 }) else { return }
        lock.withLock { total += piece.seconds }
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false

    var isSet: Bool { lock.withLock { on } }

    func set() { lock.withLock { on = true } }
}

private final class StopReasons: @unchecked Sendable {
    private let lock = NSLock()
    private var reasons: [String] = []

    var all: [String] { lock.withLock { reasons } }

    func add(_ reason: String) { lock.withLock { reasons.append(reason) } }
}
