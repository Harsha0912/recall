import RecallCore

@testable import RecallScreen

extension FrameRecorder {
    /// Hands one frame straight to the recorder, as if the source had just
    /// captured it with this privacy answer.
    func handle(_ frame: ScreenFrame, blockedBy reason: ExclusionReason? = nil) async {
        await handle(CheckedFrame(frame: frame, blockedBy: reason))
    }
}
