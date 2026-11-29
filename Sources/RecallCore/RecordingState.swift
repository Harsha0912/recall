import Foundation

/// The shared on and off switches every recorder follows.
///
/// `RecordingControl` in RecallKit keeps this in `<data folder>/control.json`
/// so the app, the CLI and the local server all see the same switches. A
/// missing key in the file takes the default below, so older files still load.
public struct RecordingState: Equatable, Codable, Sendable {
    /// True stops every recorder. Nothing is captured while paused.
    public var paused: Bool
    /// System audio (the other side of a call) records only while this is
    /// true. The microphone does not depend on it.
    public var callMode: Bool
    /// False means text only: the screen's pixels are not recorded.
    public var visualRecordEnabled: Bool
    /// Not a switch but a request: `recall delete` sets it to the current
    /// time, and the running app then drops the audio and video it holds in
    /// memory (`CaptureSource.discardBuffered`). Nil when never asked.
    public var discardBuffersRequestedAt: Date?

    public init(
        paused: Bool = false,
        callMode: Bool = false,
        visualRecordEnabled: Bool = true,
        discardBuffersRequestedAt: Date? = nil
    ) {
        self.paused = paused
        self.callMode = callMode
        self.visualRecordEnabled = visualRecordEnabled
        self.discardBuffersRequestedAt = discardBuffersRequestedAt
    }

    public init(from decoder: Decoder) throws {
        let defaults = RecordingState()
        let container = try decoder.container(keyedBy: CodingKeys.self)
        paused = try container.decodeIfPresent(Bool.self, forKey: .paused) ?? defaults.paused
        callMode = try container.decodeIfPresent(Bool.self, forKey: .callMode) ?? defaults.callMode
        visualRecordEnabled =
            try container.decodeIfPresent(Bool.self, forKey: .visualRecordEnabled)
            ?? defaults.visualRecordEnabled
        discardBuffersRequestedAt = try container.decodeIfPresent(
            Date.self,
            forKey: .discardBuffersRequestedAt
        )
    }

    /// What a recorder does when `control.json` cannot be read: stop. If the
    /// user had paused and the file broke, recording again would be worse
    /// than a gap.
    public static let unreadable = RecordingState(paused: true)

    /// Whether system audio should record right now.
    public var recordsSystemAudio: Bool { !paused && callMode }

    /// Whether the visual record should capture right now.
    public var recordsScreenPixels: Bool { !paused && visualRecordEnabled }

    private enum CodingKeys: String, CodingKey {
        case paused, callMode, visualRecordEnabled, discardBuffersRequestedAt
    }
}
