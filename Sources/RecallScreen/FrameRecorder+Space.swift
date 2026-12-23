import Foundation
import RecallCore

extension FrameRecorder {
    func canStartVideo() -> Bool {
        let recovering = videoGap.hold != nil
        if let reason = videoSpace.hold(in: context.dataDirectory, recovering: recovering) {
            videoGap.stop(reason, at: now())
            return false
        }
        guard recovering else { return true }
        guard !isAway(), displaysAwake() else { return false }
        guard let control = savedControl?() else { return true }
        return control.recordsScreenPixels && control.visualTrial == state.visualTrial
    }

    func watchVideoSpace() {
        guard wantsCapture, capturing || videoGap.hold != nil else {
            spaceWatch?.cancel()
            spaceWatch = nil
            return
        }
        guard spaceWatch == nil else { return }
        spaceWatch = Task { [weak self, interval = videoSpace.interval] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                await self.checkVideoSpace()
            }
        }
    }

    func checkVideoSpace() async {
        guard wantsCapture else { return }
        if capturing {
            guard let reason = videoSpace.hold(in: context.dataDirectory, recovering: false)
            else {
                saveLongVideos()
                return
            }
            videoGap.stop(reason, at: now())
            recentFrames?.forgetAll()
        } else if videoGap.hold == nil || restartTask != nil {
            return
        }
        await followState()
    }

    func holdAfterSave(_ reason: VideoSpace.Hold, unsaved: ClosedSegment? = nil) {
        let mustStop = capturing && videoGap.hold == nil
        videoGap.stop(reason, at: unsaved?.startedAt ?? now())
        videoGap.unsavedFrames += unsaved?.frames.count ?? 0
        recentFrames?.forgetAll()
        if mustStop {
            Task { await self.followState() }
        }
    }
}
