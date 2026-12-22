import Foundation
import RecallCore

@testable import RecallAudio
@testable import RecallKit
@testable import RecallScreen
@testable import RecallStorage

final class LossScreen: ScreenSnapshotProvider, @unchecked Sendable {
    static let each = 3.0
    private let lock = NSLock()
    private let start = Date()
    private let name: String
    private var last = Date()
    private var longest = 0.0

    init(_ name: String) { self.name = name }

    var shown: Int { Int(Date().timeIntervalSince(start) / Self.each) + 1 }

    var longestGap: Double {
        lock.withLock { max(longest, Date().timeIntervalSince(last)) }
    }

    func snapshot() throws -> ScreenSnapshot? {
        let now = Date()
        lock.withLock {
            longest = max(longest, now.timeIntervalSince(last))
            last = now
        }
        let number = Int(now.timeIntervalSince(start) / Self.each)
        var random = PerfRandom(state: UInt64(number + 1) &* 7_919)
        return ScreenSnapshot(
            appName: "Loss",
            bundleID: "test.Loss",
            windowTitle: "\(name) screen \(number)",
            text: PerfText.block(&random) + PerfText.block(&random),
            capturedAt: now
        )
    }
}

final class LossSound: AudioInput, @unchecked Sendable {
    private let lock = NSLock()
    private var send: (@Sendable (AudioSamples) -> Void)?
    private var stopped = false
    private var sent = 0

    var seconds: Double {
        lock.withLock { Double(sent) / Double(AudioChunk.transcriptionSampleRate) }
    }

    func permission() -> AudioPermission { .granted }

    func start(
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        lock.withLock { send = onSamples }
        Thread.detachNewThread { [self] in
            let count = AudioChunk.transcriptionSampleRate / 10
            let begun = Date()
            let clock = ContinuousClock.now
            var random = PerfRandom(state: 5)
            var index = 0
            while !lock.withLock({ stopped }) {
                let at = Double(index) / 10
                let wait = at + 0.1 - Date().timeIntervalSince(begun)
                if wait > 0 { usleep(UInt32(wait * 1_000_000)) }
                let samples = (0..<count).map { _ in Float.random(in: -0.4...0.4, using: &random) }
                onSamples(
                    AudioSamples(
                        samples: samples,
                        startedAt: begun.addingTimeInterval(at),
                        heardAt: clock + .milliseconds(index * 100)
                    )
                )
                lock.withLock { sent += count }
                index += 1
            }
        }
    }

    func stop() async { lock.withLock { stopped = true } }
}

struct LossHandler: AudioChunkHandler {
    func handle(_ chunk: AudioChunk) async throws {}
}

final class LossBeat: @unchecked Sendable {
    private let lock = NSLock()
    private var worst = 0.0
    private var task: Task<Void, Never>?

    func start() {
        task = Task { [self] in
            while !Task.isCancelled {
                let begun = ContinuousClock.now
                try? await Task.sleep(for: .milliseconds(50))
                let late = (ContinuousClock.now - begun) / .seconds(1) - 0.05
                lock.withLock { worst = max(worst, late) }
            }
        }
    }

    func stop() -> Double {
        task?.cancel()
        return lock.withLock { worst }
    }
}

enum Loss {
    static func scene(
        _ name: String,
        _ serve: Serve,
        call: ServeCall?,
        clients: Int,
        atLeast: Double
    ) async throws {
        let before = ServeGauge.footprint()
        let screen = LossScreen(name)
        let source = ScreenTextSource(
            pipeline: CapturePipeline(
                provider: screen,
                store: serve.database.moments,
                exclusions: ExclusionList(bundleIDs: [], hosts: [], privateWindowMarkers: [])
            ),
            interval: 2,
            isTrusted: { true }
        )
        let sound = LossSound()
        let recorder = StreamRecorder(
            input: sound,
            saver: AudioSegmentSaver(
                database: serve.database,
                mediaFiles: LazyMediaFiles(dataDirectory: serve.folder, keyStore: PerfKeys()),
                workFolder: serve.folder.appendingPathComponent("work")
            ),
            chunker: AudioChunker(stream: .mic),
            timing: .standard,
            isAway: { false }
        )
        let from = Date()
        let queue = ChunkQueue(handler: LossHandler())
        let beat = LossBeat()
        try await source.start()
        await recorder.turnOn(sendingTo: queue)
        beat.start()
        try await Task.sleep(for: .seconds(4))
        let peak = ServePeak()
        let loaded = ContinuousClock.now
        if let call {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                let group = DispatchGroup()
                for _ in 0..<clients {
                    group.enter()
                    Thread.detachNewThread {
                        _ = serve.socket.answer(call)
                        group.leave()
                    }
                }
                group.notify(queue: .global()) { done.resume() }
            }
        }
        let busy = (ContinuousClock.now - loaded) / .seconds(1)
        if busy < atLeast { try await Task.sleep(for: .seconds(atLeast - busy)) }
        let shown = screen.shown
        let gap = screen.longestGap
        let worst = beat.stop()
        await source.stop()
        await recorder.turnOff(keepingOpenChunk: true)
        queue.finish()
        let highest = peak.finish()
        let titles = Set(
            try serve.database.moments.moments(
                from: from.addingTimeInterval(-1),
                to: Date().addingTimeInterval(1),
                withText: false
            ).map(\.windowTitle).filter { $0.hasPrefix(name + " screen") }
        )
        let kept = try serve.database.audioSegments.segments(
            from: from.addingTimeInterval(-1),
            to: Date().addingTimeInterval(60)
        ).reduce(0.0) { $0 + $1.endedAt.timeIntervalSince($1.startedAt) }
        print(
            String(
                format:
                    "LOSS\t%@\tanswers took %.1f s\tscreens shown %d saved %d\tlongest without looking %.1f s\tsound heard %.1f s saved %.1f s\ttasks late by %.1f s\tMB %.0f to %.0f",
                name as NSString, busy, shown, titles.count, gap, sound.seconds, kept, worst,
                before, highest
            )
        )
    }

    static func run(_ folder: URL) async throws {
        let serve = try await Serve(folder)
        let all = serve.calls()
        func call(_ name: String) -> ServeCall {
            guard let found = all.first(where: { $0.name == name }) else { fatalError(name) }
            return found
        }
        let errors = call("MCP errors, everything")
        let activity = call("MCP activity, everything")
        try await scene("quiet", serve, call: nil, clients: 0, atLeast: 12)
        for clients in [1, 4, 8] {
            try await scene(
                "errors x\(clients)", serve, call: errors, clients: clients, atLeast: 12
            )
        }
        try await scene("activity x4", serve, call: activity, clients: 4, atLeast: 12)
        try await scene("activity x8", serve, call: activity, clients: 8, atLeast: 12)
        serve.server.stop()
    }
}
