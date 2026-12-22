import Foundation
import RecallKit

struct FullBackupStatus: Equatable {
    static let offlineGap =
        "If you delete something while Recall can’t reach Google Drive, and lose this Mac before it "
        + "can again, restoring can bring it back."
    static let whenOff =
        "Off. Your screen text, transcripts and database stay on this Mac."
    private static let contents =
        "an encrypted copy of your screen text, transcripts, database and settings, and all "
        + "finished video and audio, to a hidden folder in your Google Drive. Browser video that "
        + "Recall saved without an address stays on this Mac."
    static let whatGoes = "Recall sends " + contents
    static let whatWouldGo = "If you turn this on, Recall will send " + contents
    static let recordingsContinue =
        "New video and audio keep going to Google Drive until you also turn off “Keep old video "
        + "and audio on Google Drive”."

    var isOn = false
    var isTurningOff = false
    var isRunning = false
    var needsSignIn = false
    var turnedOnAt: Date?
    var lastFinishedAt: Date?
    var problem: String?
    var isStale = false
    var driveIsNearlyFull = false
    var deletionsWaiting = false
    var recordings: RecordingsOnDrive?
    var isUnreadable = false

    init() {}

    init(
        _ state: FullBackupState?,
        isRunning: Bool,
        needsSignIn: Bool,
        deletionsWaiting: Bool,
        recordings: RecordingsOnDrive? = nil,
        now: Date
    ) {
        guard let state else { return }
        isOn = !state.isTurningOff
        isTurningOff = state.isTurningOff
        self.isRunning = isRunning
        self.needsSignIn = needsSignIn
        self.deletionsWaiting = deletionsWaiting
        self.recordings = needsSignIn ? nil : recordings
        turnedOnAt = state.turnedOnAt
        lastFinishedAt = state.lastFinishedAt
        problem = state.problem
        isStale = state.isStale(now: now)
        driveIsNearlyFull = state.driveIsNearlyFull
    }

    var menuWarning: String? {
        if isUnreadable { return "Backup Needs Attention" }
        if isTurningOff { return nil }
        guard isOn else { return nil }
        if isStale { return "Backup Has Stopped" }
        if needsSignIn { return "Backup Needs Google Sign-In" }
        if driveIsNearlyFull { return "Google Drive Is Almost Full" }
        return nil
    }

    func lines(now: Date = Date()) -> [String] {
        if isUnreadable {
            return [
                "Recall can’t read its backup settings, so no backup runs. Turn this off, then on "
                    + "again to fix it."
            ]
        }
        if isTurningOff {
            return [
                "Turning off. No more backups are sent. Recall is still removing the last one "
                    + "from Google Drive."
            ] + (problem.map { ["Last try: \($0)"] } ?? [])
        }
        guard isOn else { return [Self.whenOff, Self.whatWouldGo] }
        var lines = [Self.whatGoes]
        if isRunning {
            lines.append("Backing up now…")
        }
        if let lastFinishedAt {
            let when = lastFinishedAt.formatted(date: .abbreviated, time: .shortened)
            lines.append("Last backup of your text and database: \(when).")
        } else {
            lines.append("The first backup of your text and database hasn’t finished yet.")
        }
        lines += recordingLines
        if isStale, let since = lastFinishedAt ?? turnedOnAt {
            let days = max(1, Int(now.timeIntervalSince(since) / 86_400))
            lines.append("No backup has finished for \(days) days.")
        }
        if let problem, !isRunning { lines.append("Last try: \(problem)") }
        if driveIsNearlyFull {
            lines.append("Google Drive is almost full. The next backup may not fit.")
        }
        if deletionsWaiting {
            lines.append(
                "Something you deleted may still be in an older backup. Recall is removing it."
            )
        }
        lines.append(Self.offlineGap)
        return lines
    }

    private var recordingLines: [String] {
        guard let recordings else {
            return [
                "Recall hasn’t been able to check your recordings on Google Drive. Some may not be "
                    + "there."
            ]
        }
        let when = recordings.through.formatted(date: .abbreviated, time: .shortened)
        var lines: [String] = []
        switch recordings.count.waiting {
        case 0: break
        case 1:
            lines.append(
                "1 recording isn’t safely on Google Drive yet. If you lose this Mac now, it’s gone."
            )
        case let waiting:
            lines.append(
                "\(waiting) recordings aren’t safely on Google Drive yet. If you lose this Mac now, "
                    + "they’re gone."
            )
        }
        switch recordings.count.missing {
        case 0: break
        case 1:
            lines.append(
                "1 older recording won’t play after a restore. It isn’t on this Mac, and there’s "
                    + "no usable copy in this Google account. It may be in another account you "
                    + "used, or its copy was deleted."
            )
        case let missing:
            lines.append(
                "\(missing) older recordings won’t play after a restore. They aren’t on this Mac, "
                    + "and there’s no usable copy in this Google account. They may be in another "
                    + "account you used, or their copies were deleted."
            )
        }
        if recordings.count.waiting == 0 {
            let which =
                recordings.count.missing == 0 ? "All video and audio" : "All other video and audio"
            lines.append("\(which) that finished before \(when) is in this Google account.")
        }
        if recordings.lastTryFailed {
            lines.append("The last try to send recordings had problems. Recall keeps trying.")
        }
        return lines
    }
}

struct RecordingsOnDrive: Equatable {
    var count: RecordingsCount
    var through: Date
    var lastTryFailed = false
}
