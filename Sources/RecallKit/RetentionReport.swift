import Foundation
import RecallCore
import RecallStorage

public struct RetentionReport: Equatable, Sendable {
    public var policy: RetentionPolicy
    public var dryRun: Bool
    public var audioSegments: [AudioSegment]
    public var videoSegments: [VideoSegment]
    public var localOnly = 0
    public var frames: Int
    public var filesDeleted = 0
    public var fileErrors: [String] = []
    public var sweptFiles = 0
    public var budget: BudgetReport?
    public var backups: [String] = []
    public var textRecords = 0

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

    public func limitNote(calendar: Calendar = .current, locale: Locale = .current) -> String? {
        guard let budget, let note = budget.deletionNote(calendar: calendar, locale: locale)
        else { return nil }
        let isLow = policy.fitsFreeSpace && budget.budget < policy.budgetBytes ?? 0
        return note + " To keep more, \(isLow ? "free up space or " : "")set a higher limit in "
            + "config.json."
    }

    public var summary: String {
        let verb = dryRun ? "Would delete" : "Deleted"
        let audio = "\(audioSegments.count) audio files older than \(policy.audioDays) days"
        let video = "\(videoSegments.count) video files older than \(policy.videoDays) days"
        let frameText = dryRun ? "" : " (\(frames) frames)"
        let local =
            localOnly == 0
            ? ""
            : ", and \(BudgetReport.localOnlyText(localOnly)) older than \(policy.videoDays) days"
        let ages = "\(verb) \(audio) and \(video)\(frameText)\(local)."
        let kept =
            policy.textDays.map { " \(verb) \(textRecords) text records older than \($0) days." }
            ?? ((budget?.textRecords ?? 0) == 0 ? " Text is kept." : "")
        let backupDays = DatabaseUpgrade.backupDays
        let removed =
            backups.isEmpty
            ? "" : " \(verb) \(backups.count) database backups older than \(backupDays) days."
        return ages + kept + removed + (budget.map { " " + $0.summary } ?? "")
    }
}
