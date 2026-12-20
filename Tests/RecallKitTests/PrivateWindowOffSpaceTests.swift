import CoreGraphics
import Foundation
import RecallCore
import Testing

@testable import RecallAudio
@testable import RecallKit
@testable import RecallScreen

private final class Source: SystemAudioSource, @unchecked Sendable {
    private let lock = NSLock()
    private var onSamples: (@Sendable (AudioSamples) -> Void)?

    func permission() -> AudioPermission { .granted }

    func listedApps(session: Int) async throws -> [ListedApp] {
        [
            ListedApp(processID: 10, bundleID: "us.zoom.xos"),
            ListedApp(processID: 30, bundleID: "com.google.Chrome"),
        ]
    }

    func start(
        session: Int,
        filter: SystemAudioFilter,
        authorized: @escaping @Sendable () -> Bool,
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        lock.withLock { self.onSamples = onSamples }
    }

    func update(session: Int, filter: SystemAudioFilter) async throws {}

    func stop(session: Int) async {
        lock.withLock { onSamples = nil }
    }

    func play(_ level: Float, seconds: Double, from start: Date) {
        let deliver = lock.withLock { onSamples }
        let piece = AudioChunk.transcriptionSampleRate / 10
        for index in 0..<Int((seconds * 10).rounded()) {
            deliver?(
                AudioSamples(
                    samples: Array(repeating: level, count: piece),
                    startedAt: start.addingTimeInterval(Double(index) / 10),
                    heardAt: heard(start.addingTimeInterval(Double(index) / 10))
                )
            )
        }
    }
}

private final class Watch: AudioOutputWatch, @unchecked Sendable {
    private let lock = NSLock()
    private var playing = false
    private var onChange: (@Sendable (AudioOutputEvent) -> Void)?

    func start(onChange: @escaping @Sendable (AudioOutputEvent) -> Void) -> Bool {
        lock.withLock { self.onChange = onChange }
        return true
    }

    func stop() {
        lock.withLock { onChange = nil }
    }

    func processes() -> [AudioProcess]? {
        let on = lock.withLock { playing }
        return [
            AudioProcess(
                objectID: 4,
                processID: 31,
                parentProcessID: 30,
                bundleID: "com.google.Chrome.helper",
                isRunningOutput: on
            )
        ]
    }

    func startPlaying() {
        let onChange = lock.withLock {
            playing = true
            return self.onChange
        }
        onChange?(.output(objectID: 4))
    }
}

private final class Collected: @unchecked Sendable {
    private let lock = NSLock()
    private var pieces: [AudioSamples] = []

    func add(_ piece: AudioSamples) {
        lock.withLock { pieces.append(piece) }
    }

    var all: [AudioSamples] { lock.withLock { pieces } }
}

private let base = Date(timeIntervalSinceReferenceDate: 900_000_000)
private let origin = ContinuousClock.now

private func heard(_ date: Date) -> ContinuousClock.Instant {
    origin + .nanoseconds(Int64((date.timeIntervalSince(base) * 1_000_000_000).rounded()))
}

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date) {
        current = start
    }

    var now: ContinuousClock.Instant { lock.withLock { heard(current) } }

    func set(_ date: Date) {
        lock.withLock { current = date }
    }
}

@Test func aPrivateWindowOnAnotherSpaceDropsItsAudioFromTheFirstSample() async throws {
    let privateOffSpace = ScreenWindow(
        windowID: 40,
        processID: 30,
        title: "Docs - Google Chrome (Incognito)",
        frame: CGRect(x: 0, y: 25, width: 1_200, height: 800),
        isOnScreen: false
    )
    let noAccessibility = BrowserWindowReads(unreadable: [40], trusted: false)
    let privacy = AudioPrivacySurvey.privacy(
        apps: [
            ScreenApp(processID: 10, bundleID: "us.zoom.xos", name: "zoom.us"),
            ScreenApp(processID: 30, bundleID: "com.google.Chrome", name: "Google Chrome"),
        ],
        windows: [privateOffSpace],
        reads: noAccessibility,
        exclusions: .defaults
    )
    #expect(privacy.doubts == [.privateWindow(app: "Google Chrome")])
    let silence = SystemAudioPrivacy.silence(from: privacy)
    #expect(!silence.everything)

    let start = base
    let clock = Clock(start)
    let source = Source()
    let watch = Watch()
    let heard = Collected()
    let input = SystemAudioInput(
        silencedApps: { silence },
        source: source,
        runningApps: {
            [
                ListedApp(processID: 10, bundleID: "us.zoom.xos"),
                ListedApp(processID: 30, bundleID: "com.google.Chrome"),
            ]
        },
        now: { clock.now },
        refreshInterval: nil,
        outputWatch: watch
    )
    try await input.start(onSamples: { heard.add($0) }, onStop: { _ in })

    let call: Float = 0.2
    let callAndPrivate: Float = 0.7
    source.play(call, seconds: 2, from: start)
    clock.set(start.addingTimeInterval(1.5))
    await input.refreshFilter()
    clock.set(start.addingTimeInterval(2))
    watch.startPlaying()
    source.play(callAndPrivate, seconds: 2, from: start.addingTimeInterval(2))
    clock.set(start.addingTimeInterval(4))
    await input.refreshFilter()
    await input.stop()

    let pieces = heard.all
    #expect(pieces.allSatisfy { $0.samples.allSatisfy { abs($0 - call) < 0.0001 } })
    #expect(pieces.allSatisfy { $0.startedAt < start.addingTimeInterval(1.5) })
    #expect(pieces.count == 15)
}
