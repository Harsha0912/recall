import Foundation
import RecallCore
import RecallKit
import RecallStorage

/// The REST and MCP server on 127.0.0.1, started and stopped with the app.
///
/// NOT BUILT YET: this is an empty placeholder so the app's list does not
/// change when the server lands. That work fills it in here and keeps
/// `init(context:control:)`. It can search through `context.database`,
/// pause and resume through `control`, and delete recent history with
/// `RecentDeleter`. It must bind to `RecallServer.bindAddress` only.
public actor LocalServer: CaptureSource {
    public nonisolated let name = "Local server"

    private let context: CaptureContext
    private let control: RecordingControl

    public init(context: CaptureContext, control: RecordingControl) {
        self.context = context
        self.control = control
    }

    public func start() async throws {}

    public func stop() async {}

    /// The server keeps answering while recording is paused, so it ignores
    /// the switches.
    public func apply(_ state: RecordingState) async {}

    public func statusLine() async -> String {
        "not built yet"
    }
}
