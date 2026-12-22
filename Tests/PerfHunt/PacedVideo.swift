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

final class SetClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = day0
    var now: Date {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

enum PacedVideo {
    static func run(width: Int, height: Int, frames: Int, gap: Double, step: Double) async throws {
        let folder = try scratch("paced")
        defer { try? FileManager.default.removeItem(at: folder) }
        let context = try VideoRuns.context(folder, tier: .heavy)
        let source = PushFrames()
        let clock = SetClock()
        let recorder = FrameRecorder(
            context: context, source: source, frontWindow: OpenFront(),
            now: { clock.now }, recentFrames: RecentFrames()
        )
        let screen = SyntheticScreen(width: width, height: height)
        let watch = PeakWatch()
        let label = "paced \(width)x\(height) gap_ms \(Int(gap * 1_000)) step \(step)"
        try await recorder.start()
        say("\(label) start: footprint \(f(Usage.of().footprint))")
        var before = Usage.of()
        for index in 0..<frames {
            let at = Double(index) * step
            clock.now = day0.addingTimeInterval(at)
            if let frame = autoreleasepool(invoking: { screen.frame(at: at, start: day0) }) {
                await source.push(frame)
            }
            while await recorder.frameCounts().seen <= index {
                try await Task.sleep(for: .milliseconds(1))
            }
            try await Task.sleep(for: .seconds(gap))
            if (index + 1) % max(1, frames / 8) == 0 {
                let now = Usage.of()
                let counts = await recorder.frameCounts()
                say(
                    "\(label) frame \(index + 1): footprint \(f(now.footprint)) peak \(f(watch.take())) "
                        + "kept \(counts.kept) saved \(counts.segmentsSaved) cpu_s \(f(now.cpu - before.cpu, 2))"
                )
                before = now
            }
        }
        if ProcessInfo.processInfo.environment["PERF_REGIONS"] != nil {
            say("ready for regions")
            try await Task.sleep(for: .seconds(12))
        }
        await recorder.stop()
        try await Task.sleep(for: .seconds(3))
        say("\(label) stopped: footprint \(f(Usage.of().footprint)) lifetime_peak \(f(Usage.of().lifetimePeak))")
        watch.stop()
    }
}
