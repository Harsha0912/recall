import Foundation
import RecallCore
import Testing

@testable import RecallAudio

private let call = ListedApp(processID: 10, bundleID: "com.example.call")
private let player = ListedApp(processID: 20, bundleID: "com.example.player")
private let callLevel: Float = 0.2
private let perSecond = AudioChunk.transcriptionSampleRate

private final class StickingSource: SystemAudioSource, @unchecked Sendable {
    private struct Capture {
        var filter: SystemAudioFilter
        var stuck: Bool
        var onSamples: @Sendable (AudioSamples) -> Void
    }

    private let lock = NSLock()
    private let clock: TestClock
    private var captures: [Capture] = []
    private var starts = 0
    private var filters: [SystemAudioFilter] = []

    init(clock: TestClock) { self.clock = clock }

    var startCount: Int { lock.withLock { starts } }

    var startFilters: [SystemAudioFilter] { lock.withLock { filters } }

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
            starts += 1
            filters.append(filter)
            captures.append(Capture(filter: filter, stuck: false, onSamples: onSamples))
        }
    }

    func update(session: Int, filter: SystemAudioFilter) async throws {
        lock.withLock {
            for index in captures.indices { captures[index].filter = filter }
        }
    }

    func stop(session: Int) async {
        lock.withLock { captures = [] }
    }

    func stickOpenCaptures() {
        lock.withLock {
            for index in captures.indices { captures[index].stuck = true }
        }
    }

    func play(_ sounds: [Int32: Float], from start: Date, seconds: Double) {
        let open = lock.withLock { captures }
        for index in 0..<Int((seconds * 10).rounded()) {
            let date = start.addingTimeInterval(Double(index) / 10)
            for capture in open {
                let level = capture.stuck ? 0 : Self.level(of: sounds, through: capture.filter)
                capture.onSamples(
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

private struct StuckRig {
    let clock: TestClock
    let source: StickingSource
    let input: SystemAudioInput
    let handler = CollectingHandler()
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
        let input = SystemAudioInput(
            silencedApps: { AudioSilence(bundleIDs: [player.bundleID]) },
            source: source,
            runningApps: { [call, player] },
            now: { clock.instant },
            refreshInterval: nil,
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
            now: { clock.instant }
        )
        self.clock = clock
        self.source = source
        self.input = input
        try await recorder.start()
        await recorder.apply(RecordingState(callMode: true))
    }

    func play(_ sounds: [Int32: Float], from start: Int, until end: Int) async {
        for second in stride(from: start, to: end, by: 2) {
            source.play(sounds, from: clock.wall(at: Double(second)), seconds: 2)
            clock.set(clock.wall(at: Double(second + 2)))
            await input.refreshFilter()
        }
    }

    func savedSeconds(of level: Float) async -> Double {
        await recorder.stop()
        await recorder.waitForChunkHandler()
        let samples = handler.chunks.reduce(0) { total, chunk in
            total + chunk.samples.filter { abs($0 - level) < 0.0001 }.count
        }
        return Double(samples) / Double(perSecond)
    }
}

@Test func soundComesBackWhenARunningCaptureDeliversOnlyZeros() async throws {
    let rig = try await StuckRig(playing: [call])
    await rig.play([call.processID: callLevel], from: 0, until: 6)
    rig.source.stickOpenCaptures()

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
