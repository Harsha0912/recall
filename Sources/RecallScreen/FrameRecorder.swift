import Foundation
import RecallCore
import RecallStorage

/// Keeps the screen's pixels next to the text: the visual record.
///
/// NOT BUILT YET: this is an empty placeholder so the app's list of sources
/// does not change when the visual record lands. That work fills it in here,
/// in this module, and keeps `init(context:)`. `FrameSource` sketches the
/// capture side.
///
/// What it must do when built:
/// - capture each display at `context.visualRecord` resolution and rate,
///   leaving out excluded apps and private windows with `SCContentFilter`,
/// - write encrypted video segments with `context.mediaFiles.store()` and
///   save `VideoSegment` and `FrameRecord` rows through `context.database.video`,
/// - capture only while `state.recordsScreenPixels` is true.
public actor FrameRecorder: CaptureSource {
    public nonisolated let name = "Visual record"

    private let context: CaptureContext
    private var state = RecordingState()

    public init(context: CaptureContext) {
        self.context = context
    }

    public func start() async throws {}

    public func stop() async {}

    public func apply(_ state: RecordingState) async {
        self.state = state
    }

    public func statusLine() async -> String {
        "not built yet"
    }
}
