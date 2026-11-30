import Foundation

/// The shared on and off switches every recorder follows.
///
/// `RecordingControl` in RecallKit keeps this in `<data folder>/control.json`
/// so the app, the CLI and the local server all see the same switches. A
/// missing key in the file takes the default below, so older files still load.
public struct RecordingState: Equatable, Codable, Sendable {
    /// True stops every recorder. Nothing is captured while paused.
    ///
    /// Setting it, from any program, ends a timed pause: a pause or resume
    /// you choose yourself must never be undone later by an old timer. So
    /// "pause for 15 minutes" sets `paused` first and `pausedUntil` after.
    public var paused: Bool {
        didSet { pausedUntil = nil }
    }
    /// When a timed pause ("pause for 15 minutes") ends, or nil for a pause
    /// with no end. It lives in `control.json`, so `recall pause`, the
    /// local server and a restart of the app all see it.
    public var pausedUntil: Date?
    /// System audio (the other side of a call) records only while this is
    /// true. The microphone does not depend on it.
    public var callMode: Bool
    /// False means text only: the screen's pixels are not recorded.
    public var visualRecordEnabled: Bool
    /// Not a switch but a request: `recall delete` sets it to the current
    /// time, and the running app then drops the audio and video it holds in
    /// memory (`CaptureSource.discardBuffered`). Nil when never asked.
    public var discardBuffersRequestedAt: Date?
    /// Nobody is at the Mac: the screen is locked, the screensaver runs or
    /// another user took over. Recorders stop like for a pause, but save
    /// what they hold instead of throwing it away, because locking the
    /// screen is not a request to forget. The app sets this in memory only
    /// (`AwayGate`); it is never saved in `control.json`.
    public var isAway = false

    public init(
        paused: Bool = false,
        callMode: Bool = false,
        visualRecordEnabled: Bool = true,
        discardBuffersRequestedAt: Date? = nil,
        pausedUntil: Date? = nil
    ) {
        self.paused = paused
        self.pausedUntil = pausedUntil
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
        pausedUntil = try container.decodeIfPresent(Date.self, forKey: .pausedUntil)
    }

    /// What a recorder does when `control.json` cannot be read: stop. If the
    /// user had paused and the file broke, recording again would be worse
    /// than a gap.
    public static let unreadable = RecordingState(paused: true)

    /// True when a timed pause has run its time at `now`.
    public func timedPauseIsOver(at now: Date) -> Bool {
        guard paused, let pausedUntil else { return false }
        return now >= pausedUntil
    }

    /// True when nothing should be captured right now: paused by the user,
    /// or nobody at the Mac. Only `paused` also throws away what recorders
    /// hold in memory.
    public var isStopped: Bool { paused || isAway }

    /// Whether system audio should record right now.
    public var recordsSystemAudio: Bool { !isStopped && callMode }

    /// Whether the visual record should capture right now.
    public var recordsScreenPixels: Bool { !isStopped && visualRecordEnabled }

    private enum CodingKeys: String, CodingKey {
        case paused, callMode, visualRecordEnabled, discardBuffersRequestedAt, pausedUntil
    }
}
