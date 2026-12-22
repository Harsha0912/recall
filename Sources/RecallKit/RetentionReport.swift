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
    public var problems: [String] = []
    public var deletedFirst = 0
    public var ranOutOfSpace = false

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
        budget?.deletionNote(calendar: calendar, locale: locale).flatMap(withAdvice)
    }

    func withAdvice(_ deletion: String) -> String? {
        guard let budget else { return nil }
        let gigabytes = (max(budget.after, budget.budget) + 999_999_999) / 1_000_000_000
        return deletion + " To keep more, \(budget.keepsHistory ? "free up space, or " : "")"
            + "set storage.budgetGB above \(gigabytes) in config.json and reopen Recall."
    }

    public var hasFailures: Bool {
        !fileErrors.isEmpty || !problems.isEmpty || budget?.errors.isEmpty == false
    }

    private var trouble: String {
        var text = ""
        if deletedFirst > 0 {
            text +=
                " The disk was full, so Recall deleted \(deletedFirst) old recording "
                + "file\(deletedFirst == 1 ? "" : "s") before it could change the database."
        }
        if let first = fileErrors.first {
            text += " Deletions that failed: \(fileErrors.count), first: \(first)."
        }
        if !problems.isEmpty {
            text += " Some of it could not be done: \(problems.joined(separator: "; "))."
        }
        if ranOutOfSpace {
            text += " This disk is full. Free up some space, and the next run tries again."
        }
        return text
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
        return ages + kept + removed + (budget.map { " " + $0.summary } ?? "") + trouble
    }
}
