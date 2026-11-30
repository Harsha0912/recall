import RecallCore

@testable import RecallScreen

extension FrameRecorder {
    func handle(_ frame: ScreenFrame, blockedBy reason: ExclusionReason? = nil) async {
        await handle(CheckedFrame(frame: frame, blockedBy: reason))
    }
}
