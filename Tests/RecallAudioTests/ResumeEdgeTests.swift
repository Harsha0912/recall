import Foundation
import Testing
import os

@testable import RecallAudio

private let app = ListedApp(processID: 10, bundleID: "com.example.call")

private final class Heard: Sendable {
    private let pieces = OSAllocatedUnfairLock(initialState: [AudioSamples]())
    func add(_ piece: AudioSamples) { pieces.withLock { $0.append(piece) } }
    var levels: Set<Float> { pieces.withLock { Set($0.flatMap(\.samples)) } }
}

private final class Clocks: Sendable {
    private struct State {
        var awake = 0.0
        var asleep = 0.0
        var away = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let instant = ContinuousClock.now
    private let uptime = SuspendingClock.now

    var now: ContinuousClock.Instant {
        state.withLock { instant + .seconds($0.awake + $0.asleep) }
    }
    var up: SuspendingClock.Instant { state.withLock { uptime + .seconds($0.awake) } }
    var awake: Double { state.withLock { $0.awake } }
    var isAway: Bool { state.withLock { $0.away } }

    func pass(_ seconds: Double) { state.withLock { $0.awake += seconds } }
    func sleep(_ seconds: Double) { state.withLock { $0.asleep += seconds } }
    func setAway(_ away: Bool) { state.withLock { $0.away = away } }
}

private final class DirectSource: SystemAudioSource, @unchecked Sendable {
    private let deliver = OSAllocatedUnfairLock<(@Sendable (AudioSamples) -> Void)?>(
        initialState: nil
    )
    private let onList: @Sendable () -> Void

    init(onList: @escaping @Sendable () -> Void) { self.onList = onList }

    func permission() -> AudioPermission { .granted }
    func listedApps(session: Int) async throws -> [ListedApp] {
        onList()
        return [app]
    }
    func start(
        session: Int,
        filter: SystemAudioFilter,
        authorized: @escaping @Sendable () -> Bool,
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        deliver.withLock { $0 = onSamples }
    }
    func update(session: Int, filter: SystemAudioFilter) async throws {}
    func stop(session: Int) async { deliver.withLock { $0 = nil } }
    func send(_ piece: AudioSamples) { deliver.withLock { $0 }?(piece) }
}

enum SoundStream: CaseIterable, Sendable {
    case microphone, system
}

private struct SoundRig {
    let clocks = Clocks()
    let heard = Heard()
    let batcher: AudioSampleBatcher
    let source: DirectSource
    let input: SystemAudioInput
    let stream: SoundStream

    init(_ stream: SoundStream, pausedWhileOpening: Bool = false) async throws {
        self.stream = stream
        let (clocks, heard) = (clocks, heard)
        if pausedWhileOpening, stream == .microphone { clocks.setAway(true) }
        source = DirectSource { if pausedWhileOpening { clocks.setAway(true) } }
        batcher = AudioSampleBatcher(
            minimumSamples: 1,
            openedAt: clocks.up,
            isAway: { clocks.isAway },
            deliver: { heard.add($0) }
        )
        input = SystemAudioInput(
            silencedApps: { AudioSilence(bundleIDs: []) },
            source: source,
            runningApps: { [app] },
            now: { clocks.now },
            uptime: { clocks.up },
            refreshInterval: nil,
            deadline: SurveyDeadline(timeout: .seconds(600)),
            sourceDeadline: SurveyDeadline(timeout: .seconds(600)),
            filterDeadline: SurveyDeadline(timeout: .seconds(600))
        )
        guard stream == .system else { return }
        input.meeting.useManual(true)
        try await input.start(
            generation: input.bufferedGeneration,
            isAway: { clocks.isAway },
            onSamples: { heard.add($0) },
            onStop: { _ in }
        )
    }

    func send(
        _ level: Float,
        late: Double = 0,
        lasting seconds: Double = 0.1,
        usable: Bool = true
    ) {
        var piece = AudioSamples(
            samples: Array(repeating: level, count: Int(seconds * 16_000)),
            startedAt: Date(timeIntervalSinceReferenceDate: 1_000 + clocks.awake),
            heardAt: clocks.now - .seconds(seconds)
        )
        piece.captured = CaptureTime(secondsAgo: usable ? late + seconds : nil, uptime: clocks.up)
        switch stream {
        case .microphone: batcher.add(piece, at: clocks.now, uptime: clocks.up)
        case .system: source.send(piece)
        }
    }

    func kept() async -> Set<Float> {
        if stream == .system {
            clocks.pass(1)
            await input.refreshFilter()
            await input.stop()
        }
        return heard.levels
    }
}

@Suite(.timeLimit(.minutes(4))) struct ResumeEdgeTests {
    @Test(arguments: SoundStream.allCases, [0.21, 2])
    func aLongPieceAcrossResumeIsDroppedWhole(_ stream: SoundStream, length: Double) async throws {
        let rig = try await SoundRig(stream)
        rig.clocks.setAway(true)
        rig.send(0.1)
        rig.clocks.pass(5)
        rig.clocks.setAway(false)
        rig.clocks.pass(length - 0.01)
        rig.send(0.2, lasting: length)
        rig.clocks.pass(length + 0.01)
        rig.send(0.3, lasting: length)
        #expect(await rig.kept() == [0.3])
    }

    @Test(arguments: SoundStream.allCases)
    func aPieceAcrossResumeOrPauseIsDropped(_ stream: SoundStream) async throws {
        let rig = try await SoundRig(stream)
        rig.clocks.setAway(true)
        rig.send(0.1)
        rig.clocks.pass(5)
        rig.send(0.2)
        rig.clocks.pass(0.05)
        rig.clocks.setAway(false)
        rig.clocks.pass(0.05)
        rig.send(0.3)
        rig.clocks.pass(0.11)
        rig.send(0.4)
        #expect(await rig.kept() == [0.4])
    }

    @Test(arguments: SoundStream.allCases, [0.5, 3, 10])
    func soundFromAPauseHandedOverLateIsDropped(_ stream: SoundStream, late: Double) async throws {
        let rig = try await SoundRig(stream)
        rig.clocks.pass(30)
        rig.clocks.setAway(true)
        rig.send(0.1, late: late)
        rig.clocks.pass(20)
        rig.clocks.setAway(false)
        for step in 0..<Int((late - 0.1) * 10) {
            rig.send(0.2, late: late)
            if step == 2 { rig.clocks.sleep(3_600) }
            rig.clocks.pass(0.1)
        }
        rig.clocks.pass(0.3)
        rig.send(0.4, late: 0)
        #expect(await rig.kept() == [0.4])
    }

    @Test(arguments: [true, false])
    func audibleSoundDroppedAfterResumeCountsAsMissed(audible: Bool) async throws {
        let rig = try await SoundRig(.system)
        rig.clocks.pass(30)
        rig.clocks.setAway(true)
        rig.send(0, late: 1)
        rig.clocks.pass(1)
        rig.clocks.setAway(false)
        #expect(!rig.input.lock.withLock { rig.input.held.missedSound })
        rig.send(audible ? 0.2 : 0, late: 3, lasting: 0.5)
        #expect(rig.input.lock.withLock { rig.input.held.missedSound } == audible)
        rig.clocks.pass(1)
        rig.send(0.3)
        #expect(await rig.kept() == [0.3])
    }

    @Test(arguments: SoundStream.allCases)
    func soundFromBeforeAPauseIsDroppedWhenItArrivesLater(_ stream: SoundStream) async throws {
        let rig = try await SoundRig(stream)
        rig.clocks.pass(30)
        rig.clocks.setAway(true)
        rig.send(0.1, late: 1)
        rig.clocks.pass(1)
        rig.clocks.setAway(false)
        rig.send(0.2, late: 3)
        rig.clocks.pass(0.2)
        rig.send(0.3)
        #expect(await rig.kept() == [0.3])
    }

    @Test(arguments: SoundStream.allCases)
    func twoPausesCloseTogetherEachDropTheirSound(_ stream: SoundStream) async throws {
        let rig = try await SoundRig(stream)
        for _ in 0..<3 {
            rig.clocks.setAway(true)
            rig.send(0.1)
            rig.clocks.pass(0.2)
            rig.clocks.setAway(false)
            rig.send(0.2, late: 0.1)
            rig.clocks.pass(0.1)
        }
        rig.clocks.pass(0.1)
        rig.send(0.3)
        #expect(await rig.kept() == [0.3])
    }

    @Test(arguments: SoundStream.allCases)
    func soundWithoutAUsableTimeWaitsTwoSecondsAfterResume(_ stream: SoundStream) async throws {
        let rig = try await SoundRig(stream)
        rig.send(0.05, usable: false)
        rig.clocks.setAway(true)
        rig.send(0.1, usable: false)
        rig.clocks.pass(5)
        rig.clocks.setAway(false)
        rig.send(0.2, usable: false)
        rig.clocks.pass(1.9)
        rig.send(0.2, usable: false)
        rig.clocks.pass(0.2)
        rig.send(0.3, usable: false)
        #expect(await rig.kept().isDisjoint(with: [0.1, 0.2]))
        #expect(rig.heard.levels.contains(0.3))
    }

    @Test(arguments: SoundStream.allCases)
    func lateSoundWithoutAPauseIsAllKept(_ stream: SoundStream) async throws {
        let rig = try await SoundRig(stream)
        rig.clocks.pass(30)
        rig.send(0.1, late: 10)
        rig.clocks.pass(0.1)
        rig.send(0.2, late: 3)
        rig.clocks.pass(0.1)
        rig.send(0.3, usable: false)
        #expect(await rig.kept() == [0.1, 0.2, 0.3])
    }

    @Test(arguments: SoundStream.allCases)
    func soundFromBeforeADiscardIsDroppedWhenItArrivesLater(_ stream: SoundStream) async throws {
        let rig = try await SoundRig(stream)
        rig.clocks.pass(30)
        rig.send(0.1)
        if stream == .microphone { rig.batcher.discard() } else { rig.input.discardHeld() }
        rig.send(0.2, late: 3)
        rig.clocks.pass(0.2)
        rig.send(0.3)
        let kept = await rig.kept()
        #expect(!kept.contains(0.2))
        #expect(kept.contains(0.3))
    }

    @Test(arguments: SoundStream.allCases, [0.2, 3])
    func aNewInputDropsSoundFromBeforeItOpened(_ stream: SoundStream, late: Double) async throws {
        let rig = try await SoundRig(stream)
        rig.send(0.1, late: late)
        rig.clocks.pass(0.05)
        rig.send(0.2)
        rig.clocks.pass(0.06)
        rig.send(0.3)
        rig.clocks.pass(0.1)
        rig.send(0.4)
        #expect(await rig.kept() == [0.3, 0.4])
    }

    @Test func systemSoundDoesNotOpenDuringAPause() async throws {
        await #expect(throws: CancellationError.self) {
            _ = try await SoundRig(.system, pausedWhileOpening: true)
        }
    }

    @Test func aMicrophoneOpenedDuringAPauseDropsThatPause() async throws {
        let rig = try await SoundRig(.microphone, pausedWhileOpening: true)
        rig.clocks.pass(5)
        rig.clocks.setAway(false)
        rig.clocks.pass(0.2)
        rig.send(0.1, late: 1)
        rig.clocks.pass(0.2)
        rig.send(0.2)
        #expect(await rig.kept() == [0.2])
    }

    @Test(arguments: SoundStream.allCases)
    func aNewlyOpenedInputWaitsTwoSecondsWithoutAUsableTime(_ stream: SoundStream) async throws {
        let rig = try await SoundRig(stream)
        rig.send(0.1, usable: false)
        rig.clocks.pass(1.9)
        rig.send(0.2, usable: false)
        rig.clocks.pass(0.2)
        rig.send(0.3, usable: false)
        #expect(await rig.kept() == [0.3])
    }

    @Test func onlyAPlausibleCaptureTimeIsUsed() {
        let now = SuspendingClock.now
        #expect(CaptureTime(secondsAgo: 0.5, uptime: now) == .at(now - .seconds(0.5)))
        for bad in [nil, -1, 0, 60, Double.nan, .infinity] as [Double?] {
            #expect(CaptureTime(secondsAgo: bad, uptime: now) == .unknown)
        }
    }
}
