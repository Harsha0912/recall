import CoreVideo
import Foundation
import RecallCore

@testable import RecallScreen
@testable import RecallStorage

actor PushFrames: FrameSource {
    private var send: (@Sendable (ScreenFrame) -> Void)?
    func start(
        settings: FrameSourceSettings,
        onFrame: @escaping @Sendable (ScreenFrame) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws { send = onFrame }
    func stop() async { send = nil }
    func push(_ frame: ScreenFrame) { send?(frame) }
}

struct OpenFront: FrontWindowCheck {
    func block(for frame: ScreenFrame) -> FrontWindowBlock? { nil }
}

final class NoEncoder: VideoSegmentEncoder {
    let width: Int
    let height: Int
    init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
    func append(_ pixelBuffer: CVPixelBuffer, at offset: TimeInterval) async throws -> Bool { true }
    func finish(at offset: TimeInterval) async throws -> Data { Data(count: 1_000) }
    func cancel() {}
}

let noEncoder: MakeVideoEncoder = { width, height in NoEncoder(width: width, height: height) }

enum Level: String, CaseIterable {
    case draw, compare, full
}

enum Hours {
    static let sizes = [(1_280, 832), (1_920, 1_080)]

    static func context(_ folder: URL) throws -> CaptureContext {
        let key = DatabaseKey.random()
        return CaptureContext(
            config: RecallConfig(dataDirectory: folder, transcriptionTier: .light),
            hardware: .light,
            database: try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore()),
            mediaFiles: LazyMediaFiles { try EncryptedFileStore(dataDirectory: folder, key: key) }
        )
    }

    static func run(_ level: Level, _ show: Show, displays: Int, seconds: Double) async throws {
        let folder = try scratch("hours")
        defer { try? FileManager.default.removeItem(at: folder) }
        let context = try context(folder)
        let rate = context.visualRecord.maxFramesPerSecond
        let painters = sizes.prefix(displays).map { Painter(width: $0.0, height: $0.1, show: show) }
        let source = PushFrames()
        let recorder = FrameRecorder(
            context: context, source: source, frontWindow: OpenFront(),
            segmentDuration: FrameRecorder.defaultSegmentDuration, now: { Date() },
            makeEncoder: level == .compare ? noEncoder : nil
        )
        if level != .draw { try await recorder.start() }
        let held = HeldFrames(maxFramesPerSecond: rate, displays: displays)
        let watch = PeakWatch()
        try await Task.sleep(for: .seconds(2))
        _ = watch.take()
        let machine = try Machine.read()
        let before = Usage.of()
        let begin = ContinuousClock.now
        var drawing = 0.0
        var step = 0
        var middle = ""
        while (ContinuousClock.now - begin) / .seconds(1) < seconds {
            let due = begin + .seconds(Double(step) / rate)
            try await Task.sleep(until: due, clock: .continuous)
            for (index, painter) in painters.enumerated() {
                let start = threadCPU()
                let buffer = painter.next(step)
                drawing += threadCPU() - start
                if level == .draw { continue }
                held.add(ScreenFrame(pixelBuffer: buffer, capturedAt: Date(), displayID: UInt32(index + 1)))
            }
            try await Task.sleep(until: due + .seconds(0.5 / rate), clock: .continuous)
            for frame in held.surveyFinished(startedAt: .now, appliedAt: nil, tightened: false) {
                await source.push(frame)
            }
            step += 1
            if step == Int(seconds * rate) - 10 {
                let soFar: Double = (ContinuousClock.now - begin) / .seconds(1)
                let moved = Machine.moved(machine, try Machine.read(), wall: soFar)
                middle = "recording_MB \(f(Usage.of().footprint)) \(moved)"
            }
        }
        if level != .draw { await recorder.stop() }
        try await Task.sleep(for: .seconds(1))
        let wall = (ContinuousClock.now - begin) / .seconds(1)
        let after = Usage.of()
        let counts = await recorder.frameCounts()
        let own: Double = after.cpu - before.cpu - drawing / 1_000
        let hourly: Double = 3_600 / wall
        let files: Double = Double(counts.bytesWritten) / 1e6 * hourly
        let disk: Double = (after.diskWrites - before.diskWrites) * hourly
        let logical: Double = (after.logicalWrites - before.logicalWrites) * hourly
        let wakes: Double = (after.interruptWakes - before.interruptWakes) * 60 / wall
        let problem = await recorder.problemLine() ?? "none"
        var parts: [String] = []
        parts.append("hour \(level.rawValue) \(show.rawValue) displays \(displays):")
        parts.append("self_pct \(f(own / wall * 100, 3))")
        parts.append("draw_pct \(f(drawing / 10 / wall, 3))")
        parts.append("base_MB \(f(before.footprint)) peak_MB \(f(watch.take()))")
        parts.append("pictures \(step * displays) seen \(counts.seen) kept \(counts.kept)")
        parts.append("saved \(counts.segmentsSaved) files_MB_hour \(f(files, 2))")
        parts.append("disk_MB_hour \(f(disk, 2)) logical_MB_hour \(f(logical, 2))")
        parts.append("wakes_min \(f(wakes, 0)) problem \(problem)")
        say(parts.joined(separator: " "))
        if !middle.isEmpty { say("while \(level.rawValue) \(show.rawValue) displays \(displays): " + middle) }
        watch.stop()
    }
}
