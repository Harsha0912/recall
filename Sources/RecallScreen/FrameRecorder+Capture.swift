import Foundation
import RecallCore

extension FrameRecorder {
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
                onFrame: { frame in
                    let front = frontWindow.reading()
                    continuation.yield(
                        CheckedFrame(
                            frame: frame,
                            blockedBy: front.blockedBy,
                            blockedApp: front.blockedBy == nil ? nil : front.appName,
                            frontProcessID: front.processID,
                            frontWindowTitle: front.windowTitle
                        )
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
        privacySkip.allowed()
        await source.stop()
        continuation?.finish()
        continuation = nil
        await consumer?.value
        consumer = nil
        recentFrames?.forgetAll()
        if keepOpenSegments {
            await saveOpenSegments(endingAt: now())
        } else {
            discardOpenSegments()
        }
    }

    private func sourceStopped(_ reason: String, capture: Int) async {
        guard capture == captureCount, capturing else { return }
        problem = "stopped (\(reason))"
        await stopCapture(keepOpenSegments: true)
        scheduleRestart(because: reason)
    }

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

struct CheckedFrame: Sendable {
    var frame: ScreenFrame
    var blockedBy: ExclusionReason?
    var blockedApp: String?
    var frontProcessID: Int32?
    var frontWindowTitle: String?
}
