import Foundation
import RecallKit
import RecallScreen

extension AppDelegate {
    func makeQuietWatch() -> QuietWatch {
        let gate = awayGate
        let watch = QuietWatch(isAway: { gate.isAway }) { [weak self] stop in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.quietStopChanged(stop) }
            }
        }
        watch.start()
        return watch
    }

    private func quietStopChanged(_ stop: QuietStop?) {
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
