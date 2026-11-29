import Foundation
import RecallCore
import RecallStorage

/// Records the microphone, and system audio while call mode is on.
///
/// NOT BUILT YET: this is an empty placeholder so the app's list of sources
/// does not change when audio capture lands. The audio capture work fills it
/// in here, in this module, and keeps `init(context:chunkHandler:)`.
///
/// What it must do when built:
/// - record each stream into short encrypted files with
///   `context.mediaFiles.store()` and save an `AudioSegment` for each,
/// - convert to 16 kHz mono and hand each finished `AudioChunk` to
///   `chunkHandler`, off the audio thread,
/// - record nothing while `paused`, and system audio only while
///   `state.recordsSystemAudio` is true.
public actor AudioRecorder: CaptureSource {
    public nonisolated let name = "Audio"

    private let context: CaptureContext
    private let chunkHandler: any AudioChunkHandler
    private var state = RecordingState()

    public init(
        context: CaptureContext,
        chunkHandler: (any AudioChunkHandler)? = nil
    ) {
        self.context = context
        self.chunkHandler = chunkHandler ?? TranscribingChunkHandler(context: context)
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
