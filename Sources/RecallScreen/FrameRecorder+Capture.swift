import Foundation
import RecallCore

// Starting and stopping the frame source to match the switches, and
// starting it again when it stops by itself.

extension FrameRecorder {
    /// Starts or stops capture to match the switches.
    ///
    /// Switch changes can arrive while an earlier start or stop is still
    /// waiting on ScreenCaptureKit, so each change waits for the one before.
    func followState() async {
        let previous = lastChange
        let change = Task {
            await previous?.value
            await self.startOrStopCapture()
        }
        lastChange = change
        await change.value
    }

    private func startOrStopCapture() async {
        let wanted = started && context.visualRecord.enabled && state.recordsScreenPixels
        if wanted && !capturing {
            await startCapture()
        } else if !wanted && capturing {
            // Pause throws the open segment away; locking the screen,
            // text-only mode and quit save it.
            await stopCapture(keepOpenSegments: !state.paused)
        } else if state.paused {
            discardOpenSegments()
        }
        if !wanted {
            restartTask?.cancel()
            restartTask = nil
            problem = nil
        }
    }

    private func startCapture() async {
        restartTask?.cancel()
        restartTask = nil
        keeper.reset()
        captureCount += 1
        let current = captureCount
        let (frames, continuation) = AsyncStream.makeStream(
            of: CheckedFrame.self,
            // If saving falls behind, drop old frames instead of holding
            // ScreenCaptureKit's buffers.
            bufferingPolicy: .bufferingNewest(2)
        )
        let settings = FrameSourceSettings(
            resolutionScale: context.visualRecord.resolutionScale,
            maxFramesPerSecond: context.visualRecord.maxFramesPerSecond,
            exclusions: context.config.exclusions
        )
        let frontWindow = self.frontWindow
        do {
            try await source.start(
                settings: settings,
                // The privacy check runs here, when the frame is captured,
                // not later when it is handled: by then the user may have
                // switched away from a blocked site. It reads the front
                // window through Accessibility, a few milliseconds, for each
                // changed frame (at most one or two a second per display).
                onFrame: { frame in
                    continuation.yield(
                        CheckedFrame(frame: frame, blockedBy: frontWindow.blockingReason())
                    )
                },
                onStop: { [weak self] reason in
                    Task { await self?.sourceStopped(reason, capture: current) }
                }
            )
        } catch {
            continuation.finish()
            scheduleRestart(because: "\(error)")
            return
        }
        problem = nil
        capturing = true
        self.continuation = continuation
        consumer = Task {
            for await frame in frames {
                await self.handle(frame)
            }
        }
    }

    func stopCapture(keepOpenSegments: Bool) async {
        capturing = false
        await source.stop()
        continuation?.finish()
        continuation = nil
        await consumer?.value
        consumer = nil
        if keepOpenSegments {
            await saveOpenSegments(endingAt: now())
        } else {
            discardOpenSegments()
        }
    }

    /// The source stopped by itself: ScreenCaptureKit ended a stream (the
    /// user clicked stop in the screen sharing menu, a display went away,
    /// the permission was taken back) or the displays changed. Save what
    /// is open, say so in the status line, and start again after a wait.
    private func sourceStopped(_ reason: String, capture: Int) async {
        guard capture == captureCount, capturing else { return }
        problem = "stopped (\(reason))"
        await stopCapture(keepOpenSegments: true)
        scheduleRestart(because: reason)
    }

    /// Tries to start again after a wait that doubles with each failure in
    /// a row. The status line says why, until a start works.
    private func scheduleRestart(because reason: String) {
        failuresInARow += 1
        let delay = restartTiming.delay(afterFailures: failuresInARow)
        problem = "stopped (\(reason)), trying again in \(Int(delay.rounded(.up))) s"
        restartTask?.cancel()
        let wait = restartTiming.wait
        restartTask = Task { [weak self] in
            try? await wait(delay)
            guard !Task.isCancelled else { return }
            await self?.followState()
        }
    }
}

/// How long the visual record waits before it starts again after its
/// source stopped: `first`, doubling each time, at most `longest`.
struct RestartTiming: Sendable {
    var first: TimeInterval = 2
    var longest: TimeInterval = 60
    var wait: @Sendable (TimeInterval) async throws -> Void = {
        try await Task.sleep(for: .seconds($0))
    }

    func delay(afterFailures failures: Int) -> TimeInterval {
        let doublings = Double(max(0, min(failures - 1, 10)))
        return min(longest, first * pow(2, doublings))
    }
}

/// A captured frame, with the privacy answer at the time it was captured.
struct CheckedFrame: Sendable {
    var frame: ScreenFrame
    /// Why the front window must not be recorded, or nil.
    var blockedBy: ExclusionReason?
}
