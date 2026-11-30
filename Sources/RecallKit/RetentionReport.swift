import Foundation
import RecallCore
import RecallStorage

/// What one `RetentionJob.run` deleted, or would delete in a dry run.
public struct RetentionReport: Equatable, Sendable {
    public var policy: RetentionPolicy
    public var dryRun: Bool
    public var audioSegments: [AudioSegment]
    public var videoSegments: [VideoSegment]
    /// Frames removed with their video segments. Zero in a dry run.
    public var frames: Int
    public var filesDeleted = 0
    /// Files whose rows are gone but that could not be removed from disk.
    public var fileErrors: [String] = []
    /// Leftover files no row pointed at, removed by `MediaSweep`.
    public var sweptFiles = 0

    public init(
        policy: RetentionPolicy,
        dryRun: Bool,
        audioSegments: [AudioSegment] = [],
        videoSegments: [VideoSegment] = [],
        frames: Int = 0
    ) {
        self.policy = policy
        self.dryRun = dryRun
        self.audioSegments = audioSegments
        self.videoSegments = videoSegments
        self.frames = frames
    }

    /// One line for the log, `app-status.json` and the CLI. Never holds
    /// captured content, only counts and the policy.
    public var summary: String {
        let verb = dryRun ? "Would delete" : "Deleted"
        let audio = "\(audioSegments.count) audio files older than \(policy.audioDays) days"
        let video = "\(videoSegments.count) video files older than \(policy.videoDays) days"
        let frameText = dryRun ? "" : " (\(frames) frames)"
        return "\(verb) \(audio) and \(video)\(frameText). Text is kept."
    }
}
