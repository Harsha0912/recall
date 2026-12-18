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
        if wanted && capturing && keeper.steady != state.visualTrial.steadySampling {
            await stopCapture(keepOpenSegments: true)
        }
        if wanted && !capturing {
            await startCapture()
        } else if !wanted && capturing {
            await stopCapture(keepOpenSegments: !state.paused)
        } else if state.paused {
            recentFrames?.forgetAll()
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
        keeper = FrameKeeper(
            steady: state.visualTrial.steadySampling,
            maxFramesPerSecond: context.visualRecord.maxFramesPerSecond
        )
        captureCount += 1
        let current = captureCount
        let inbox = FrameInbox(
            capacity: FrameInbox.capacity(
                maxFramesPerSecond: keeper.maxFramesPerSecond,
                displays: FrameInbox.activeDisplays()
            ),
            ledger: ledger
        )
        let settings = FrameSourceSettings(
            resolutionScale: context.visualRecord.resolutionScale,
            maxFramesPerSecond: keeper.maxFramesPerSecond,
            exclusions: context.config.exclusions,
            ledger: ledger,
            trial: VisualTrial(steadySampling: keeper.steady)
        )
        let frontWindow = self.frontWindow
        let isAway = self.isAway
        ledger.watching()
        do {
            try await source.start(
                settings: settings,
                onFrame: { frame in
                    let block = frontWindow.block(for: frame)
                    inbox.put(
                        CheckedFrame(
                            frame: frame,
                            blockedBy: block?.reason,
                            blockedApp: block?.app,
                            capturedWhileAway: isAway()
                        )
                    )
                },
                onStop: { [weak self] reason in
                    Task { await self?.sourceStopped(reason, capture: current) }
                }
            )
        } catch {
            inbox.finish()
            scheduleRestart(because: "\(error)")
            return
        }
        problem = nil
        capturing = true
        self.inbox = inbox
        consumer = Task {
            for await frame in inbox.frames {
                await self.handle(frame)
            }
        }
    }

    func stopCapture(keepOpenSegments: Bool) async {
        capturing = false
        privacySkip.allowed()
        await source.stop()
        inbox?.finish()
        inbox = nil
        await consumer?.value
        consumer = nil
        recentFrames?.forgetAll()
        if keepOpenSegments && !state.paused {
            await saveOpenSegments(endingAt: now())
        } else {
            discardOpenSegments()
        }
    }

    private func sourceStopped(_ reason: String, capture: Int) async {
        let previous = lastChange
        let change = Task {
            await previous?.value
            await self.stopAndScheduleRestart(reason, capture: capture)
        }
        lastChange = change
        await change.value
    }

    private func stopAndScheduleRestart(_ reason: String, capture: Int) async {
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
    var capturedWhileAway = false
}
