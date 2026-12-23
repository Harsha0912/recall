import CoreGraphics
import CoreVideo
import Foundation
import RecallCore
import RecallProcessTestSupport
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallKit
@testable import RecallScreen

private final class GeneratedScreen: FrameSource, @unchecked Sendable {
    private let lock = NSLock()
    private var deliver: (@Sendable (ScreenFrame) -> Void)?
    private var running = false
    private var shown = 0

    var isOn: Bool { lock.withLock { running } }

    func start(
        settings: FrameSourceSettings,
        onFrame: @escaping @Sendable (ScreenFrame) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        lock.withLock {
            deliver = onFrame
            running = true
        }
    }

    func stop() async { lock.withLock { running = false } }

    func show(at seconds: [Int]) throws {
        for second in seconds {
            let place = lock.withLock {
                shown += 1
                return shown % 5 * 40
            }
            let buffer = try #require(
                PixelBuffers.make(width: 320, height: 192) { context in
                    context.setFillColor(gray: 0, alpha: 1)
                    context.fill(CGRect(x: place, y: 40, width: 96, height: 96))
                }
            )
            lock.withLock { deliver }?(
                ScreenFrame(pixelBuffer: buffer, capturedAt: time(second), displayID: 1)
            )
        }
    }
}

private final class StubEncoder: VideoSegmentEncoder, @unchecked Sendable {
    let width: Int
    let height: Int

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    func append(_ pixelBuffer: CVPixelBuffer, at offset: TimeInterval) async throws -> Bool { true }
    func finish(at offset: TimeInterval) async throws -> Data { Data("movie".utf8) }
    func cancel() {}
}

private func time(_ second: Int) -> Date {
    Date(timeIntervalSince1970: 1_800_000_000 + Double(second))
}

@Suite(.timeLimit(.minutes(4))) struct StuckVideoStartTests {
    enum Ending: CaseIterable, Sendable { case staysPaused, resumes, resumesAtOnce }

    @Test(arguments: Ending.allCases)
    func aPauseWhileTheLastSourceIsStuckStartingKeepsOnlyVideoFromOutsideIt(
        ending: Ending
    ) async throws {
        let folder = temporaryFolder()
        let control = RecordingControl(dataDirectory: folder)
        try control.write(RecordingState())
        let pause = SavedPause(control: control)
        let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
        let key = DatabaseKey.random()
        let screen = GeneratedScreen()
        let launched = ContinuousClock.now
        let video = FrameRecorder(
            context: CaptureContext(
                config: RecallConfig(dataDirectory: folder),
                hardware: .light,
                database: database,
                mediaFiles: LazyMediaFiles {
                    try EncryptedFileStore(
                        dataDirectory: folder,
                        key: key,
                        playbackFolder: folder.appendingPathComponent("playback")
                    )
                }
            ),
            source: screen,
            frontWindow: NoFrontWindowCheck(),
            segmentDuration: 10,
            now: { time(300) },
            makeEncoder: { StubEncoder(width: $0, height: $1) },
            ledger: FrameLedger(now: { launched }, write: { _ in }),
            isAway: { pause.isPaused },
            savedControl: { control.currentOrPaused() }
        )
        let stuck = LifecycleSource(name: "Stuck")
        await stuck.holdNextStart()
        let live = LiveSources(
            sources: [video, stuck],
            answerWait: { _ in try await Task.sleep(for: .seconds(3_600)) }
        )
        func saved() throws -> [Date] {
            try database.video.frames(from: .distantPast, to: .distantFuture)
                .map(\.capturedAt).sorted()
        }

        let starting = Task { await live.start(control: control) }
        await stuck.waitUntilStartIsEntered()
        #expect(screen.isOn)
        try screen.show(at: [1, 5, 12])
        try await waitUntil { try saved().count == 2 }
        #expect(try saved() == [time(1), time(5)])

        try control.update { $0.paused = true }
        if ending != .resumesAtOnce {
            try await waitUntil { !screen.isOn }
            #expect(!screen.isOn)
        }
        try screen.show(at: [100, 105, 115])
        if ending == .staysPaused {
            #expect(await stuck.count("start") == 1)
            await stuck.releaseStart()
            await starting.value
            await live.stop()
            #expect(try saved() == [time(1), time(5)])
            return
        }

        try control.update { $0.paused = false }
        await stuck.releaseStart()
        await starting.value
        try await waitUntil { screen.isOn }
        #expect(screen.isOn)
        try await waitUntil {
            await video.statusLine().hasPrefix("recording")
        }
        try screen.show(at: [200, 205, 211])
        try await waitUntil { try saved().contains(time(205)) }
        await live.stop()

        let kept = try saved()
        #expect(kept.starts(with: [time(1), time(5)]))
        #expect(kept.contains(time(200)) && kept.contains(time(205)))
        #expect(!kept.contains { $0 >= time(100) && $0 < time(200) })
    }
}
