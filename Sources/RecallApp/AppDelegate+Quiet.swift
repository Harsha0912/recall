import Foundation
import RecallKit
import RecallScreen

extension AppDelegate {
    func makeQuietWatch() -> QuietWatch {
        let gate = awayGate
        let watch = QuietWatch(isAway: { gate.isAway }) { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.showQuietStop() }
            }
        }
        watch.start()
        return watch
    }

    func noteCleaningUp() {
        let isCleaningUp = isRetentionRunning || isScrubbingFreePages
        guard controller.state.isCleaningUp != isCleaningUp else { return }
        controller.update { $0.isCleaningUp = isCleaningUp }
    }

    private func showQuietStop() {
        let stop = quietWatch.current
        guard controller.state.quietStop != stop else { return }
        if let stop {
            logger.error("quiet stop: \(stop.message, privacy: .public)")
        } else {
            logger.log("quiet stop is over")
        }
        controller.update { $0.quietStop = stop }
    }
}

extension QuietWatch {
    func follow(_ recorder: FrameRecorder?, captureInterval: TimeInterval) {
        let limits = Limits.standard(captureInterval: captureInterval)
        guard let recorder else {
            use(limits: limits, pictures: nil)
            return
        }
        use(limits: limits, pictures: { recorder.picturesReceived })
    }
}
