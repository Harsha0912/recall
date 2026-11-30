import Foundation
import RecallCore
import RecallStorage

/// Measures what the visual record costs before the README promises
/// anything: frames kept, bytes on disk and CPU.
///
/// `runLive` records the real screen (needs Screen Recording). `runSynthetic`
/// feeds `SyntheticScreen` through the same recorder as fast as it can and
/// stamps frames with made-up times, so ten minutes of screen take seconds.
/// Both write only into the throwaway data folder of `context`.
public enum VisualSpike {
    public static func runSynthetic(
        context: CaptureContext,
        minutes: Double,
        screen: SyntheticScreen
    ) async -> VisualSpikeReport {
        let start = Date()
        let policy = context.visualRecord
        let clock = SpikeClock(start)
        let recorder = FrameRecorder(
            context: context,
            source: IdleFrameSource(),
            frontWindow: NoFrontWindowCheck(),
            now: { clock.time }
        )
        let before = ProcessUsage.current()
        var drawingSeconds = 0.0
        var frameMilliseconds: [Double] = []
        let frameCount = Int(minutes * 60 * policy.maxFramesPerSecond)
        for index in 0..<frameCount {
            let seconds = Double(index) / policy.maxFramesPerSecond
            let drawStart = ProcessUsage.threadCPUSeconds()
            guard let frame = screen.frame(at: seconds, start: start) else { continue }
            drawingSeconds += ProcessUsage.threadCPUSeconds() - drawStart
            clock.time = frame.capturedAt
            let handleStart = Date()
            await recorder.handle(CheckedFrame(frame: frame, blockedBy: nil))
            frameMilliseconds.append(Date().timeIntervalSince(handleStart) * 1_000)
        }
        let end = start.addingTimeInterval(minutes * 60)
        await recorder.saveOpenSegments(endingAt: end)
        let after = ProcessUsage.current()
        return VisualSpikeReport(
            mode: "synthetic \(screen.width)x\(screen.height)",
            recordedSeconds: minutes * 60,
            counts: await recorder.frameCounts(),
            problem: await recorder.problemLine(),
            recorderCPUSeconds: after.cpuSeconds - before.cpuSeconds - drawingSeconds,
            peakCPUPercent: nil,
            energyJoules: nil,
            frameMilliseconds: frameMilliseconds
        )
    }

    /// Records the real screen for `minutes`, sampling this process's CPU
    /// once a second. `wait` must let the main run loop run (the CLI pumps
    /// it), because the front-window check depends on it.
    public static func runLive(
        context: CaptureContext,
        minutes: Double
    ) async throws -> VisualSpikeReport {
        let recorder = FrameRecorder(context: context)
        await recorder.apply(RecordingState())
        let before = ProcessUsage.current()
        try await recorder.start()
        var last = before
        var peak = 0.0
        let seconds = Int(minutes * 60)
        for _ in 0..<seconds {
            try await Task.sleep(for: .seconds(1))
            let now = ProcessUsage.current()
            peak = max(peak, (now.cpuSeconds - last.cpuSeconds) * 100)
            last = now
        }
        await recorder.stop()
        let after = ProcessUsage.current()
        let energy = after.energyJoules.flatMap { end in
            before.energyJoules.map { end - $0 }
        }
        return VisualSpikeReport(
            mode: "live",
            recordedSeconds: Double(seconds),
            counts: await recorder.frameCounts(),
            problem: await recorder.problemLine(),
            recorderCPUSeconds: after.cpuSeconds - before.cpuSeconds,
            peakCPUPercent: peak,
            energyJoules: energy,
            frameMilliseconds: []
        )
    }
}

/// What one spike run measured.
public struct VisualSpikeReport: Sendable {
    public var mode: String
    public var recordedSeconds: Double
    public var counts: FrameCounts
    public var problem: String?
    /// CPU time the recorder used. For a synthetic run, drawing the fake
    /// screen is already taken out.
    public var recorderCPUSeconds: Double
    public var peakCPUPercent: Double?
    public var energyJoules: Double?
    /// How long each frame took from arrival to encoder, in milliseconds.
    public var frameMilliseconds: [Double]

    /// A plain text report for the terminal. Holds no screen content.
    public var lines: [String] {
        let hours = recordedSeconds / 3_600
        let perHour = Double(counts.bytesWritten) / max(hours, 0.000_1)
        var lines = [
            "Mode:                \(mode)",
            "Recorded:            \(Self.format(recordedSeconds / 60)) minutes",
            "Frames seen:         \(counts.seen)",
            "Frames kept:         \(counts.kept)",
            "Dropped for privacy: \(counts.droppedForPrivacy)",
            "Skipped, unchanged:  \(counts.skippedUnchanged)",
            "Skipped, under 0.02% changed: \(counts.skippedTinyChange)",
            "Skipped, under 0.1% changed:  \(counts.skippedSmallChange)",
            "Segments saved:      \(counts.segmentsSaved)",
            "Bytes written:       \(counts.bytesWritten)",
            "Bytes per kept frame: \(counts.kept > 0 ? counts.bytesWritten / counts.kept : 0)",
            "Disk per hour:       \(Self.format(perHour / 1_000_000)) MB",
            "Disk per day (24 h): \(Self.format(perHour * 24 / 1_000_000_000)) GB",
            "Disk per 8 h day:    \(Self.format(perHour * 8 / 1_000_000_000)) GB",
            "Recorder CPU:        \(Self.format(recorderCPUSeconds)) s, average "
                + "\(Self.format(recorderCPUSeconds / recordedSeconds * 100))% of one core",
        ]
        if let peakCPUPercent {
            lines.append("Peak CPU (1 s):      \(Self.format(peakCPUPercent))% of one core")
        }
        if let energyJoules {
            lines.append(
                "Energy:              \(Self.format(energyJoules)) J, average "
                    + "\(Self.format(energyJoules / recordedSeconds * 1_000)) mW"
            )
        }
        let sorted = frameMilliseconds.sorted()
        if !sorted.isEmpty {
            let median = sorted[sorted.count / 2]
            let slow = sorted[min(sorted.count - 1, sorted.count * 95 / 100)]
            lines.append(
                "Per frame (wall):    median \(Self.format(median)) ms, p95 \(Self.format(slow)) ms"
            )
        }
        if let problem {
            lines.append("Problem:             \(problem)")
        }
        return lines
    }

    public static func format(_ value: Double) -> String {
        String(format: "%.2f", value)
    }
}

/// The spike's clock: the time of the frame being handled.
private final class SpikeClock: @unchecked Sendable {
    var time: Date
    init(_ time: Date) { self.time = time }
}

/// A source that never sends a frame. The synthetic spike hands frames to
/// the recorder itself.
private final class IdleFrameSource: FrameSource {
    func start(
        settings: FrameSourceSettings,
        onFrame: @escaping @Sendable (ScreenFrame) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {}
    func stop() async {}
}
