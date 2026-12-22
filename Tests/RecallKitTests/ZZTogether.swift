import CoreVideo
import Foundation
import RecallCore
import RecallTestSupport
import Testing

@testable import RecallAudio
@testable import RecallKit
@testable import RecallScreen
@testable import RecallStorage

enum Night {
    static let environment = ProcessInfo.processInfo.environment
    static let seed = UInt64(environment["RECALL_STRESS_SEED"] ?? "") ?? UInt64(Date().timeIntervalSince1970 * 1_000)
    static let seconds = Double(environment["RECALL_STRESS_SECONDS"] ?? "")
    static func megabytes() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return Int(info.phys_footprint / 1_048_576)
    }
    static func open() -> String {
        var seen: [String: Int] = [:]
        for name in (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd")) ?? [] {
            guard let fd = Int32(name) else { continue }
            var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            let found = fcntl(fd, F_GETPATH, &path) == 0
            let last = found ? URL(fileURLWithPath: String(cString: path)).lastPathComponent : "not a file"
            let exists = found && access(path, F_OK) == 0
            seen[last + (found && !exists ? " (deleted)" : ""), default: 0] += 1
        }
        return seen.sorted { $0.key < $1.key }.map { "\($0.value)x \($0.key)" }.joined(separator: ", ")
    }
    static func handles() -> Int { (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? -1 }
}

private struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time: Date
    init(cycles: Int) { time = Date().addingTimeInterval(-86_400 - Double(cycles) * 260) }
    var now: Date { lock.withLock { time } }
    func advance(_ seconds: TimeInterval) { lock.withLock { time += seconds } }
}

private final class OneShot: ScreenSnapshotProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var next: ScreenSnapshot?
    func load(_ word: String, at date: Date) {
        lock.withLock {
            next = ScreenSnapshot(
                appName: "App", bundleID: "com.example.app", windowTitle: "Window \(word)",
                text: "text \(word) end", capturedAt: date, isBrowser: false
            )
        }
    }
    func snapshot() throws -> ScreenSnapshot? {
        lock.withLock {
            defer { next = nil }
            return next
        }
    }
    func forgetLastRead() {}
    var isWaiting: Bool { lock.withLock { next != nil } }
    func unload() { lock.withLock { next = nil } }
}

private actor Frames: FrameSource {
    private var onFrame: (@Sendable (ScreenFrame) -> Void)?
    func start(
        settings: FrameSourceSettings,
        onFrame: @escaping @Sendable (ScreenFrame) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws { self.onFrame = onFrame }
    func stop() async { onFrame = nil }
    func send(_ frame: ScreenFrame) { onFrame?(frame) }
}

private final class PlainEncoder: VideoSegmentEncoder, @unchecked Sendable {
    let width: Int
    let height: Int
    init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
    func append(_ pixelBuffer: CVPixelBuffer, at offset: TimeInterval) async throws -> Bool { true }
    func finish(at offset: TimeInterval) async throws -> Data { Data("generated movie".utf8) }
    func cancel() {}
}

private final class Mic: AudioInput, @unchecked Sendable {
    private let lock = NSLock()
    private var sink: (@Sendable (AudioSamples) -> Void)?
    func permission() -> AudioPermission { .granted }
    func start(
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws { lock.withLock { sink = onSamples } }
    func stop() async { lock.withLock { sink = nil } }
    func play(at start: Date) {
        let samples = (0..<80_000).map { $0 < 16_000 ? Float(0) : Float(sin(Double($0) * 0.2) * 0.3) }
        let deliver = lock.withLock { sink }
        deliver?(AudioSamples(samples: samples, startedAt: start, heardAt: .now))
    }
}

private struct Quiet: AudioChunkHandler {
    func handle(_ chunk: AudioChunk) async throws {}
}

private actor SometimesFails: CaptureSource {
    nonisolated let name: String
    private let wrapped: any CaptureSource
    private(set) var running = false
    private(set) var failures = 0
    private var dice: Dice
    init(_ wrapped: any CaptureSource, seed: UInt64) {
        dice = Dice(state: seed ^ 0xF1A)
        self.wrapped = wrapped
        name = wrapped.name
    }
    func start() async throws {
        if Int.random(in: 0..<10, using: &dice) < 0 {
            failures += 1
            throw CocoaError(.fileReadUnknown)
        }
        try await wrapped.start()
        running = true
    }
    func stop() async {
        running = false
        await wrapped.stop()
    }
    func apply(_ state: RecordingState) async { await wrapped.apply(state) }
    func statusLine() async -> String { await wrapped.statusLine() }
    func discardBuffered() async { await wrapped.discardBuffered() }
}

private enum Ending: CaseIterable { case pause, lock, sleep, stop }

private struct Window {
    let word: String
    let from: Date
    let to: Date
    let allowed: Bool
    let ending: Ending
    let busy: Bool
}

@MainActor
private func live(_ life: UInt64, cycles: Int) async throws -> (windows: Int, busy: Int, failures: Int, problems: Int) {
    var dice = Dice(state: life)
    let rig = try LifecycleRig()
    let folder = rig.folder
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let keys = InMemoryKeyStore()
    let url = folder.appendingPathComponent("recall.db")
    let database = try RecallDatabase(databaseURL: url, keyStore: keys)
    let writer = try RecallDatabase(databaseURL: url, keyStore: keys)
    database.database.setBusyTimeout(milliseconds: 0)
    let key = DatabaseKey.random()
    let playback = folder.appendingPathComponent("playback")
    let media = LazyMediaFiles { try EncryptedFileStore(dataDirectory: folder, key: key, playbackFolder: playback) }
    let context = CaptureContext(
        config: RecallConfig(dataDirectory: folder), hardware: .heavy, database: database, mediaFiles: media
    )
    let clock = FakeClock(cycles: cycles)
    let gate = rig.gate
    let provider = OneShot()
    let screen = ScreenTextSource(
        pipeline: CapturePipeline(provider: provider, store: database.moments, exclusions: .defaults),
        interval: 0.02, isTrusted: { true }, isAway: { gate.isAway }
    )
    let flaky = SometimesFails(screen, seed: life)
    let mic = Mic()
    let audio = AudioRecorder(
        context: context, chunkHandler: Quiet(), inputs: [.mic: mic],
        options: AudioRecorderOptions(streams: [.mic]), workFolder: folder.appendingPathComponent("work"),
        watchesSleep: false, isAway: gate.audioCheck
    )
    let frames = Frames()
    let video = FrameRecorder(
        context: context, source: frames, frontWindow: NoFrontWindowCheck(), segmentDuration: 300,
        now: { clock.now }, makeEncoder: { PlainEncoder(width: $0, height: $1) },
        displaysAwake: { true }, isAway: { gate.isAway }, removalInterval: .milliseconds(20)
    )
    let sources = LiveSources(
        sources: ([flaky, audio, video] as [any CaptureSource]).map { AwayAwareSource(wrapping: $0, gate: gate) }
    )
    rig.coordinator.sources = sources
    var windows: [Window] = []
    var dark = false

    func settle() async {
        await rig.coordinator.idle()
        await sources.follow(rig.control)
        await rig.coordinator.idle()
        await video.savesFinished()
    }
    func feed(_ word: String) async throws {
        provider.load(word, at: clock.now)
        for step in [0.5, 2.5] {
            dark.toggle()
            let shade: CGFloat = dark ? 0 : 1
            if let buffer = PixelBuffers.make(width: 64, height: 64, draw: { context in
                context.setFillColor(gray: shade, alpha: 1)
                context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            }) {
                await frames.send(ScreenFrame(pixelBuffer: buffer, capturedAt: clock.now.addingTimeInterval(step), displayID: 1))
            }
        }
        mic.play(at: clock.now)
    }
    func change(_ ending: Ending, blocking: Bool) async throws {
        switch ending {
        case .pause:
            try rig.control.update { $0.paused = blocking }
            rig.coordinator.controlChanged()
        case .lock: rig.system.send(blocking ? .lock : .unlock)
        case .sleep: rig.system.send(blocking ? .sleep : .wake)
        case .stop: if blocking { rig.coordinator.stopSources() } else { rig.coordinator.startSources() }
        }
        await settle()
    }

    var problems = 0
    func complain(_ text: String) {
        problems += 1
        print("error: TOGETHER seed \(life) cycles \(cycles) \(text)")
    }

    rig.coordinator.startSources()
    await settle()
    for cycle in 0..<cycles {
        let ready = Date().addingTimeInterval(10)
        while await !flaky.running, Date() < ready { try await Task.sleep(for: .milliseconds(2)) }
        await settle()
        clock.advance(60)
        let ending = Ending.allCases.randomElement(using: &dice) ?? .lock
        let busy = Int.random(in: 0..<10, using: &dice) < 4
        let kept = await video.frameCounts().kept
        let from = clock.now
        try await feed("allowed\(cycle)word")
        while Date() < ready {
            let frame = await video.frameCounts().kept >= kept + 2
            let sound = await audio.isHoldingAudio()
            if frame, sound, !provider.isWaiting { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        _ = await screen.statusLine()
        clock.advance(6)
        windows.append(Window(word: "allowed\(cycle)word", from: from, to: clock.now, allowed: true, ending: ending, busy: busy))
        if busy { try writer.database.execute("BEGIN IMMEDIATE") }
        try await change(ending, blocking: true)
        if busy {
            try await Task.sleep(for: .milliseconds(Int.random(in: 0...60, using: &dice)))
            try writer.database.execute("COMMIT")
        }
        clock.advance(60)
        let shut = clock.now
        try await feed("blocked\(cycle)word")
        try await Task.sleep(for: .milliseconds(50))
        provider.unload()
        _ = await screen.statusLine()
        clock.advance(6)
        windows.append(Window(word: "blocked\(cycle)word", from: shut, to: clock.now, allowed: false, ending: ending, busy: busy))
        clock.advance(60)
        try await change(ending, blocking: false)
    }
    clock.advance(60)
    rig.coordinator.stopSources()
    await rig.coordinator.idle()
    await video.savesFinished()

    let next = try RecallDatabase(databaseURL: url, keyStore: keys)
    let sweep = MediaSweep(database: next, mediaFolder: MediaFolder(dataDirectory: folder), playbackFolder: playback, mediaFiles: media)
    for pass in 1...2 {
        let report = try sweep.run(now: Date().addingTimeInterval(3_600))
        if report.lost > 0 || report.unread > 0 || !report.errors.isEmpty { complain("sweep \(pass) \(report)") }
    }
    let pictures = try next.video.segments(from: .distantPast, to: .distantFuture)
    let sounds = try next.audioSegments.segments(from: .distantPast, to: .distantFuture)
    for window in windows {
        let what = "\(window.word) ended by \(window.ending) busy \(window.busy)"
        let movies = pictures.filter { $0.startedAt < window.to && $0.endedAt > window.from }.count
        let clips = sounds.filter { $0.startedAt < window.to && $0.endedAt > window.from }.count
        let words = try next.moments.search(window.word).count
        if window.allowed {
            let wanted = window.ending == .pause ? 0 : 1
            if movies != wanted { complain("\(what): \(movies) videos, wanted \(wanted)") }
            if clips != wanted { complain("\(what): \(clips) sounds, wanted \(wanted)") }
            if words != 1 { complain("\(what): \(words) texts, wanted 1") }
        } else if movies + clips + words > 0 {
            complain("LEAK \(what): \(movies) videos \(clips) sounds \(words) texts")
        }
    }
    let rows = Set(pictures.map(\.file) + sounds.map(\.file))
    let root = MediaFolder(dataDirectory: folder).root
    let onDisk = Set(MediaSweep.files(under: root).map { "\(MediaFolder.folderName)/\($0)" })
    if rows != onDisk { complain("rows without files \(rows.subtracting(onDisk).count), files without rows \(onDisk.subtracting(rows).sorted())") }
    let failures = await flaky.failures
    await rig.finish()
    return (windows.count, windows.filter(\.busy).count, failures, problems)
}

@Suite(.serialized) struct ZZTogether {
    @Test func realRecordersKeepAndDropExactlyWhatTheyShould() async throws {
        let end = Date().addingTimeInterval(Night.seconds ?? 45)
        var total = (lives: 0, windows: 0, busy: 0, failures: 0, problems: 0)
        while Date() < end {
            let base = Night.seed &+ UInt64(total.lives)
            let results = try await withThrowingTaskGroup(of: (windows: Int, busy: Int, failures: Int, problems: Int).self) { group in
                for offset in 0..<6 { group.addTask { try await live(base &+ UInt64(offset), cycles: 8) } }
                return try await group.reduce(into: []) { $0.append($1) }
            }
            for one in results {
                total.lives += 1
                total.windows += one.windows
                total.busy += one.busy
                total.failures += one.failures
                total.problems += one.problems
            }
        }
        print("NIGHT TOGETHER \(total)")
        print("Test run with 1 tests: TOGETHER \(total) passed")
        #expect(total.lives >= 20 && total.busy > 20)
        #expect(total.problems == 0)
    }

    @Test func oneLongSessionStaysRightAndSmall() async throws {
        guard let seconds = Night.seconds else { return }
        let end = Date().addingTimeInterval(seconds)
        var seed = Night.seed &+ 500_000
        var sessions = 0
        var windows = 0
        var problems = 0
        let first = Night.megabytes()
        let handles = Night.handles()
        while Date() < end {
            let one = try await live(seed, cycles: 250)
            sessions += 1
            windows += one.windows
            problems += one.problems
            print("NIGHT OPEN \(Night.open())")
            print("NIGHT SESSION seed \(seed) windows \(one.windows) busy \(one.busy) failed starts \(one.failures) problems \(one.problems) memory \(Night.megabytes()) MB handles \(Night.handles())")
            seed &+= 1
        }
        print("NIGHT LONG sessions \(sessions) windows \(windows) problems \(problems) memory \(first) to \(Night.megabytes()) MB handles \(handles) to \(Night.handles())")
        #expect(sessions > 0 && problems == 0)
        #expect(Night.megabytes() < first + 300 && Night.handles() < handles + 60)
    }
}
