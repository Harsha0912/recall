import CoreVideo
import Foundation
import RecallCore

@testable import RecallAudio
@testable import RecallKit
@testable import RecallScreen
@testable import RecallServer
@testable import RecallStorage

final class LossScreen: ScreenSnapshotProvider, @unchecked Sendable {
    static let each = 3.0
    private let lock = NSLock()
    private let start = Date()
    private let name: String
    private var last = Date()
    private var longest = 0.0
    private var slowestLook = 0.0

    init(_ name: String) { self.name = name }

    func looked() {
        lock.withLock { slowestLook = max(slowestLook, Date().timeIntervalSince(last)) }
    }

    var longestLook: Double { lock.withLock { slowestLook } }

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
                let loud: Float = index % 25 < 20 ? 0.4 : 0.0005
                let samples = (0..<count).map { _ in Float.random(in: -loud...loud, using: &random) }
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

final class LossFrames: FrameSource, @unchecked Sendable {
    private let lock = NSLock()
    private var send: (@Sendable (ScreenFrame) -> Void)?
    private var stopped = false
    private var count = 0

    var sent: Int { lock.withLock { count } }

    func start(
        settings: FrameSourceSettings,
        onFrame: @escaping @Sendable (ScreenFrame) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        let first = lock.withLock {
            defer { send = onFrame }
            return send == nil
        }
        guard first else { return }
        Thread.detachNewThread { [self] in
            var number = 0
            while !lock.withLock({ stopped }) {
                let left = number % 2 == 0
                let buffer = PixelBuffers.make(width: 1_280, height: 800) { context in
                    context.setFillColor(CGColor(gray: left ? 1 : 0.1, alpha: 1))
                    context.fill(CGRect(x: left ? 0 : 640, y: 0, width: 640, height: 800))
                }
                if let buffer, let send = lock.withLock({ send }) {
                    send(ScreenFrame(pixelBuffer: buffer, capturedAt: Date(), displayID: 1))
                    lock.withLock { count += 1 }
                }
                number += 1
                usleep(1_000_000)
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
        _ socket: ServeSocket,
        calls: [ServeCall],
        clients: Int,
        atLeast: Double,
        keepAsking: Bool = false,
        flood: Flood? = nil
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
            isTrusted: { true },
            onReport: { _ in screen.looked() }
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
        let frames = LossFrames()
        let pictures = FrameRecorder(
            context: Perf.context(serve.database, serve.folder),
            source: frames,
            frontWindow: NoFrontWindowCheck()
        )
        let from = Date()
        let queue = ChunkQueue(handler: LossHandler())
        let beat = LossBeat()
        try await source.start()
        await recorder.turnOn(sendingTo: queue)
        try await pictures.start()
        beat.start()
        try await Task.sleep(for: .seconds(4))
        let peak = ServePeak()
        let threads = FloodThreads()
        let speed = PerfSpeed()
        let gauges = PerfGauges(folder: serve.folder, database: serve.database)
        var asked = ""
        let loaded = ContinuousClock.now
        let waits = LossWaits()
        if let flood {
            asked = try await withCheckedThrowingContinuation {
                (done: CheckedContinuation<String, any Error>) in
                Thread.detachNewThread {
                    done.resume(
                        with: Result {
                            try flood.run(
                                port: socket.port, clients: clients, seconds: atLeast,
                                in: serve.folder
                            )
                        }
                    )
                }
            }
        } else if !calls.isEmpty {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                let group = DispatchGroup()
                for client in 0..<clients {
                    group.enter()
                    Thread.detachNewThread {
                        var turn = client
                        repeat {
                            let call = calls[turn % calls.count]
                            waits.add(Serve.took { _ = socket.answer(call) } / 1_000)
                            turn += 1
                        } while keepAsking
                            && ContinuousClock.now - loaded < .seconds(atLeast)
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
        let most = threads.finish()
        let machine = speed.finish()
        let slow = gauges.finish()
        await source.stop()
        await recorder.turnOff(keepingOpenChunk: true)
        await pictures.stop()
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
            from: from,
            to: Date().addingTimeInterval(60)
        ).reduce(0.0) { $0 + max(0, $1.endedAt.timeIntervalSince(max($1.startedAt, from))) }
        let images = try serve.database.video.frames(from: from, to: Date().addingTimeInterval(1))
            .count
        print(
            String(
                format:
                    "LOSS\t%@\tanswers took %.1f s (%@)\tscreens shown %d saved %d\tlongest without looking %.1f s\tsound heard %.1f s saved %.1f s\tpictures sent %d saved %d\ttasks late by %.1f s\tMB %.0f to %.0f\tthreads %d to %d\tsame work ms %@\tlongest look %.2f s, %@",
                name as NSString, busy, (flood == nil ? waits.line : asked) as NSString, shown, titles.count, gap, sound.seconds, kept,
                frames.sent, images, worst,
                before, highest, threads.before, most, machine as NSString,
                screen.longestLook, slow as NSString
            )
        )
    }

    static func run(_ folder: URL, crowded: Bool? = nil) async throws {
        let serve = try await Serve(folder)
        try PerfGauges.prepare(folder)
        var environment = ProcessInfo.processInfo.environment
        if let crowded { environment["PERF_REMOTE"] = crowded ? "1" : "0" }
        var socket = serve.socket
        var link = "local"
        var remote: RemoteMCP?
        if environment["PERF_REMOTE"] == "1" {
            let (pairing, token) = RemotePairing.create(fullImages: false)
            let server = RemoteMCP(
                queries: serve.queries.hiding(ShareFilter()),
                pairing: pairing,
                available: { true }
            )
            socket = ServeSocket(port: try await server.start(port: 0), token: token)
            remote = server
            link = "remote"
        }
        let all = serve.calls()
        func call(_ name: String) -> ServeCall {
            guard let found = all.first(where: { $0.name == name }) else { fatalError(name) }
            return found
        }
        let check = socket.answer(call("MCP open threads, 4 hours"))
        guard String(decoding: check, as: UTF8.self).contains("\"result\"") else {
            fatalError("no answer through \(link)")
        }
        let errors = [call("MCP errors, everything")]
        let ordinary = [
            call("MCP search, medium word"), call("MCP ask, short"),
            call("MCP search, common word, 100"), call("MCP context"),
        ]
        try await scene("quiet", serve, socket, calls: [], clients: 0, atLeast: 12)
        if crowded != nil {
            let mixed = ordinary + [
                call("MCP timeline, everything, 1000"), call("MCP transcript, everything, 2000"),
            ]
            try await scene(
                "\(link) 50 questions", serve, socket, calls: [], clients: 50, atLeast: 15,
                flood: Flood(calls: mixed, token: socket.token, status: "200")
            )
            let isRemote = link == "remote"
            try await scene(
                "\(link) 500 \(isRemote ? "wrong keys" : "health checks")", serve, socket,
                calls: [], clients: 500, atLeast: 10,
                flood: Flood(
                    calls: [isRemote ? call("MCP context") : call("GET health")],
                    token: isRemote ? "wrong" : socket.token, status: isRemote ? "401" : "200"
                )
            )
            try await scene("after", serve, socket, calls: [], clients: 0, atLeast: 6)
            remote?.stop()
            serve.server.stop()
            return
        }
        if environment["PERF_SCENES"] == "slow" {
            for _ in 0..<4 {
                for clients in [4, 8] {
                    try await scene(
                        "\(link) ordinary x\(clients)", serve, socket, calls: ordinary,
                        clients: clients, atLeast: 12, keepAsking: true
                    )
                }
            }
            remote?.stop()
            serve.server.stop()
            return
        }
        if environment["PERF_SCENES"] == "busy" {
            for clients in [4, 8] {
                try await scene(
                    "\(link) ordinary x\(clients)", serve, socket, calls: ordinary,
                    clients: clients, atLeast: 15, keepAsking: true
                )
            }
            try await scene(
                "\(link) mixed x24", serve, socket,
                calls: ordinary + [
                    call("MCP timeline, everything, 1000"),
                    call("MCP transcript, everything, 2000"),
                ], clients: 24, atLeast: 15, keepAsking: true
            )
            try await scene(
                "\(link) errors x8", serve, socket, calls: errors, clients: 8, atLeast: 12
            )
            remote?.stop()
            serve.server.stop()
            return
        }
        if environment["PERF_SCENES"] == "outlier" {
            let small = [
                call("MCP context"), call("MCP timeline, everything, 1000"),
                call("MCP context, project"), call("MCP transcript, everything, 2000"),
            ]
            for clients in [8, 24] {
                try await scene(
                    "\(link) small x\(clients)", serve, socket, calls: small, clients: clients,
                    atLeast: 15, keepAsking: true
                )
            }
            try await scene(
                "\(link) errors x8", serve, socket, calls: errors, clients: 8, atLeast: 12
            )
            remote?.stop()
            serve.server.stop()
            return
        }
        if environment["PERF_SCENES"] == "small" {
            let small = [
                call("MCP context"), call("MCP timeline, everything, 1000"),
                call("MCP context, project"), call("MCP transcript, everything, 2000"),
            ]
            for clients in [8, 24] {
                try await scene(
                    "\(link) small x\(clients)", serve, socket, calls: small, clients: clients,
                    atLeast: 20, keepAsking: true
                )
            }
            try await scene(
                "\(link) small and ordinary x24", serve, socket, calls: small + ordinary,
                clients: 24, atLeast: 20, keepAsking: true
            )
            remote?.stop()
            serve.server.stop()
            return
        }
        if environment["PERF_SCENES"] != "ordinary" {
            for clients in [1, 4, 8] {
                try await scene(
                    "\(link) errors x\(clients)", serve, socket, calls: errors, clients: clients,
                    atLeast: 12
                )
            }
        }
        for clients in [1, 4, 8] {
            try await scene(
                "\(link) ordinary x\(clients)", serve, socket, calls: ordinary, clients: clients,
                atLeast: 15, keepAsking: true
            )
        }
        remote?.stop()
        serve.server.stop()
    }
}

final class LossWaits: @unchecked Sendable {
    private let lock = NSLock()
    private var seconds: [Double] = []

    func add(_ value: Double) { lock.withLock { seconds.append(value) } }

    var longest: Double { lock.withLock { seconds.max() ?? 0 } }

    var line: String {
        lock.withLock {
            let sorted = seconds.sorted()
            guard let last = sorted.last else { return "none" }
            return String(
                format: "%d, middle %.1f, slowest %.1f", sorted.count, sorted[sorted.count / 2], last
            )
        }
    }
}
