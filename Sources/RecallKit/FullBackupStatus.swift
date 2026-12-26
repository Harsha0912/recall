import Foundation
import RecallDrive
import RecallStorage

package enum BackupDeletes: Equatable, Sendable {
    case none, sent, notSent, notRecorded, damaged, unknown
}

extension FullBackup {
    static func clipsWithoutWords(
        in database: RecallDatabase,
        media: MediaFolder? = nil
    ) throws -> Int {
        try database.transcripts.pendingAudioSegments(limit: .max).count { clip in
            guard let media else { return true }
            guard let url = try? media.url(for: clip.file) else { return false }
            return FileManager.default.fileExists(atPath: url.path)
        }
    }

    package static func deletes(
        in database: RecallDatabase,
        _ state: FullBackupState?
    ) -> BackupDeletes {
        guard let state else { return .none }
        do {
            let newest = try database.newestDeletionWaiting()
            guard !state.isTurningOff else { return .none }
            if let newest, newest != state.sentDeletion { return .notSent }
            if try database.hasUnrecordedDeletion() { return .notRecorded }
            return try database.hasDeletionsWaitingForBackup() ? .sent : .none
        } catch HistoryBackupError.tablesDamaged {
            return .damaged
        } catch {
            return state.isTurningOff ? .none : .unknown
        }
    }

    static func mayHaveLeftACopy(in database: RecallDatabase) -> Bool {
        do {
            _ = try database.newestDeletionWaiting()
            return false
        } catch HistoryBackupError.tablesDamaged {
            return true
        } catch {
            return false
        }
    }
}

package struct FullBackupFacts: Equatable, Sendable {
    package var deletes = BackupDeletes.none
    package var clipsWithoutWords: Int?
    package var hasOldMacsBackup = false
    package var hasOwnBackup = true
    package var keepsArchive = false
    package var mayHaveLeftACopy = false
    package var hasLeftBackup = false
    package var earlierRecordings = 0

    package init() {}

    package init(
        _ database: RecallDatabase,
        _ state: FullBackupState?,
        in dataDirectory: URL
    ) {
        hasLeftBackup = BackupLeft.isKnown(in: dataDirectory)
        guard state != nil else {
            mayHaveLeftACopy = FullBackup.mayHaveLeftACopy(in: database)
            return
        }
        deletes = FullBackup.deletes(in: database, state)
        hasOwnBackup = (try? database.hasBackupInThisLine()) == true
        keepsArchive = GoogleDriveSwitch.isOn(in: dataDirectory)
        clipsWithoutWords = try? FullBackup.clipsWithoutWords(
            in: database,
            media: MediaFolder(dataDirectory: dataDirectory)
        )
    }
}

package enum OldMacsBackup: Equatable, Sendable {
    case none, backupIsOff, notChecked, needed
    case replaced(missing: Int)

    private static let keep =
        "Keep the older backup. If you have an old Mac, keep it too. \(FullBackupStatus.quitOldMac) "

    package var text: String? {
        switch self {
        case .none: nil
        case .backupIsOff:
            "Keep the older backup. This Mac isn’t backed up, and older recordings that aren’t on "
                + "this Mac play only while they’re in that backup. If you have an old Mac, Recall "
                + "on it can delete them from that backup. \(FullBackupStatus.quitOldMac)"
        case .notChecked:
            Self.keep + "Recall hasn’t checked yet that this Mac’s own backup has everything."
        case .needed:
            Self.keep + "This Mac’s own backup isn’t complete yet."
        case .replaced(let missing):
            "This Mac now has its own complete backup. Once you’ve checked this Mac, the older "
                + "backup can go. What an old Mac recorded after the backup you restored isn’t in "
                + "this history."
                + (missing > 0
                    ? " If an old Mac still has recordings that won’t play here, keep that Mac. If "
                        + "Recall there is still sending recordings, let it finish. Then turn off "
                        + "Open at Login and quit Recall there, because its limits can delete them."
                    : "")
        }
    }
}

package struct FullBackupStatus: Equatable, Sendable {
    package static let experimental: String? =
        "Experimental. Keep your old Mac until you’ve checked the new one."

    package static let keepsTryingNote = "Recall keeps trying."
    package static let recordsAreDamaged =
        "Recall’s backup records on this Mac are damaged, so backups have stopped. What you delete "
        + "now is deleted on this Mac, but stays in the copy on Google Drive."
    package static let deletingTheCopyYourself =
        "To delete that copy yourself, open drive.google.com in a browser with the Google account "
        + "that holds it, then Settings → Manage apps → Recall → Options → Delete hidden app data. "
        + "That deletes everything Recall keeps in that account: every full backup, also this Mac’s "
        + "current one if it’s there, another Mac’s backup, and recordings that are only there."
    static let choiceIsNotSaved =
        "Recall couldn’t save your choice yet. If it quits before it can, it may still remove the "
        + "copy."
    package static let leavingTheCopy =
        "You can turn the backup off and leave the encrypted copy on Google Drive. Someone with that "
        + "Google account and your recovery code could still restore it."
    package static let mayHaveLeftACopy =
        "Recall’s backup records on this Mac are damaged. A copy of your history may still be on "
        + "Google Drive, and it can hold what you’ve deleted since."
    package static let turnOffWithDamagedRecords = [
        "Recall’s backup records on this Mac are damaged, so it can’t remove the copy on Google "
            + "Drive. Backups have already stopped. Everything stored on this Mac stays.",
        leavingTheCopy, deletingTheCopyYourself,
    ].joined(separator: "\n\n")
    package static let howItWorksTitle = "How It Works"
    package static let madeRoomNote = "Made room? Choose Back Up Now."
    package static let whenOff =
        "Off. Recall isn’t sending your screen text, transcripts or database to Google Drive."
    package static let oldMacsBackup =
        "The older backup this history came from is still on Google Drive. Something you delete "
        + "here can still be in it."
    package static let newerNote =
        "If you lose this Mac, anything newer than the last complete backup, and up to 5 minutes of "
        + "video before it, may not come back."
    package static let deletedCanComeBack =
        "Something you deleted while Recall couldn’t reach Google Drive can come back."
    package static let ifYouLoseThisMac = newerNote + " " + deletedCanComeBack
    package static let beforeTheFirst =
        "If you lose this Mac now, anything that isn’t on Google Drive yet is lost. "
        + deletedCanComeBack
    package static let videoWithoutAddress =
        "Browser video that Recall saved without an address isn’t in the backup and will be lost."
    package static let whyWordsMatter =
        "A restore won’t add words, and pausing deletes sound from the last minute that has none yet."
    package static let inShort =
        "Once it’s on, Recall sends an encrypted copy of your history, with screen text, "
        + "transcripts, video, audio and some settings, to a hidden folder in your Google Drive. "
        + "What’s deleted on this Mac is deleted from this backup too."
    package static let databaseFirst =
        "Video and audio follow once your text and database are there."
    package static let signInForOldRecordings =
        "Sign in to Google Drive again to play recordings that are only there."
    package static let signInToTheOtherAccount =
        "You’re signed in to another Google account. Sign in to the one this history came from to "
        + "play recordings that are only there."
    package static let checkingRecordings = "Recall is checking and sending your video and audio."
    package static let leavesToo =
        "This backup removes nothing from this Mac. What’s deleted here, by you or by a storage "
        + "limit, is deleted from this backup too."
    package static func updateOtherMacs(isRestored: Bool) -> String {
        let which = isRestored ? "any other Mac" : "another Mac"
        return "If you use Recall on \(which) with this Google account, "
            + (isRestored ? "not the old one, " : "")
            + "update it there first. An older version can delete this backup when you turn off its "
            + "Google Drive setting."
    }
    package static let quitOldMac =
        "If Recall is still running there, let it finish sending its recordings (see Settings → "
        + "Storage there), then turn off Open at Login and quit it. If sending has stopped and you "
        + "can’t fix it, don’t wait. If that Mac is off, leave it off. If only Recall is quit there, "
        + "don’t open it again, and stop it from opening at login in System Settings > General, "
        + "under Login Items. If it opens anyway, quit it."
    package static let earlierCode =
        "An earlier recovery code keeps working until the older backup is removed from Google Drive."
    package static let whatGoogleSees =
        "Google can’t read what’s in the files. It does see their number, sizes and dates, which are "
        + "video or audio, and when something is deleted."
    package static let whatGoes =
        "Recall sends an encrypted copy of your screen text, transcripts, database, some settings, "
        + "video and audio to a hidden folder in your Google Drive. \(whatGoogleSees) This backup "
        + "removes nothing from this Mac. What’s deleted here, also by a storage limit, is deleted "
        + "from this backup too."
    package static let whatWouldGo =
        "Once you connect Google Drive and save your recovery code, Recall sends an encrypted copy "
        + "of your screen text, transcripts, database and some settings, and all finished video and "
        + "audio, to a hidden folder in your Google Drive. \(whatGoogleSees) Browser video that "
        + "Recall saved without an address stays on this Mac."

    package var isOn = false
    package var isTurningOff = false
    package var isLeavingCopy = false
    private var isChoiceSaved = false
    package var isRunning = false
    package var needsSignIn = false
    package var turnedOnAt: Date?
    package var lastFinishedAt: Date?
    package var lastDoneAt: Date?
    package var completeThrough: Date?
    package var isFinishDateUnknown = false
    package var isMissing = false
    package var problem: String?
    package var isRetried = false
    package var stop: BackupStop?
    package var recordingsProblem: String?
    package var recordingsStop: BackupStop?
    package var isStale = false
    package var hasTriedTooLong = false
    package var driveIsNearlyFull = false
    package var facts = FullBackupFacts()
    package var deletionProblem: String?
    package var deletionIsRetried = false
    package var recordings: RecordingsCount?
    package var savedMissing = 0
    package var isUnreadable = false
    package var restoreOffer = RestoreOffer.none
    package var olderBackups = 0
    package var clipsWithoutWordsInBackup: Int? = 0
    package var areRecordingsLate = false
    package var behindSince: Date?
    private var unknownTooLong = false
    package var isBrieflyOffline = false
    package var isAskedFor = false
    package var isWaitingAfterFailure = false
    package var isSendingRecordings = false
    package var couldNotCheckRecordings = false
    package var isRemovingOlderBackup = false
    package var isRemovingBackup = false
    package var isInOtherAccount = false
    package var signInNote: String?

    package init() {}

    package init(
        _ state: FullBackupState?,
        _ facts: FullBackupFacts = FullBackupFacts(),
        isRunning: Bool,
        needsSignIn: Bool,
        recordings: RecordingsCount? = nil,
        recordingsMoved: Bool = false,
        recordingsRoundAt: Date? = nil,
        now: Date
    ) {
        self.facts = facts
        self.needsSignIn = needsSignIn
        guard let state else { return }
        isOn = !state.isTurningOff
        isTurningOff = state.isTurningOff
        isLeavingCopy = state.leavesCopy
        isChoiceSaved = state.isLeavingCopy == true
        self.isRunning = isRunning
        hasTriedTooLong = state.hasTriedTooLong(now: now)
        self.recordings = needsSignIn ? nil : recordings
        turnedOnAt = state.missingSince ?? state.turnedOnAt
        isFinishDateUnknown = state.datesClearedAt != nil || state.hasDatesAhead(now: now)
        lastFinishedAt = FullBackupState.past(state.lastFinishedAt, now: now)
        lastDoneAt = FullBackupState.past(state.doneAt(now: now), now: now)
        completeThrough = state.completeThrough(now: now)
        savedMissing = state.recordingsMissing ?? 0
        isMissing = state.missingSince != nil
        problem = state.problem
        isRetried = state.problemIsRetried == true
        recordingsProblem = state.recordingsProblem
        recordingsStop = state.recordingsStop
        let stopsAll = recordingsStop == .otherAccount || recordingsStop == .signedOut
        stop = stopsAll ? recordingsStop : state.stop
        deletionProblem = state.deletionProblem
        deletionIsRetried = state.deletionProblemIsRetried == true
        isStale = state.isStale(now: now)
        driveIsNearlyFull = state.driveIsNearlyFull
        olderBackups = state.olderBackups?.count ?? 0
        clipsWithoutWordsInBackup = state.clipsWithoutWords
        isAskedFor = state.isAskedFor == true
        isWaitingAfterFailure = state.isWaitingAfterFailure(now: now)
        isBrieflyOffline =
            state.stop == .noConnection && (state.failures ?? 0) < Self.failuresUntilWarning
        let isFirstUploadMoving =
            completeThrough == nil && !isFinishDateUnknown && recordingsMoved
        guard !isFirstUploadMoving else { return }
        behindSince = completeThrough ?? state.countsFrom(now: now)
        let since = behindSince
        func isLate(at date: Date) -> Bool {
            since.map { date.timeIntervalSince($0) > FullBackupState.staleAfter } ?? true
        }
        if isFinishDateUnknown, isLate(at: now) { unknownTooLong = true }
        let isFailing = recordingsProblem != nil && isLate(at: now)
        let isWaiting = (self.recordings?.waiting ?? 0) > 0
        areRecordingsLate = isFailing || isWaiting && recordingsRoundAt.map(isLate) == true
    }

    private static let failuresUntilWarning = 3

    package static func olderBackupsLine(_ count: Int) -> String? {
        switch count {
        case ...0: nil
        case 1:
            "Another Recall backup is on Google Drive. This history didn’t make it, so Recall leaves "
                + "it there. It can still hold something you deleted here."
        default:
            "\(count) other Recall backups are on Google Drive. This history didn’t make them, so "
                + "Recall leaves them there. They can still hold something you deleted here."
        }
    }

    package static func leftAfterTurningOff(
        _ left: Int,
        older: Int,
        recordings: Int = 0
    ) -> String? {
        let others = left - older
        let rest: String? =
            switch others {
            case ...0: nil
            case 1:
                "One other Recall backup is still in this Google Drive. This history didn’t make "
                    + "it, so Recall left it there. It can still hold something you deleted here."
            default:
                "\(others) other Recall backups are still in this Google Drive. This history didn’t "
                    + "make them, so Recall left them there. They can still hold something you deleted "
                    + "here."
            }
        let sound: String? =
            switch recordings {
            case ...0: nil
            case 1:
                "1 recording on Google Drive belongs to another Recall backup, so Recall left it "
                    + "there."
            default:
                "\(recordings) recordings on Google Drive belong to another Recall backup, so "
                    + "Recall left them there."
            }
        let lines = [olderBackupsLine(older), rest, sound].compactMap { $0 }
        return lines.isEmpty ? nil : lines.joined(separator: "\n\n")
    }

    package var oldMac: OldMacsBackup {
        guard facts.hasOldMacsBackup else { return .none }
        guard isOn, !isTurningOff else { return .backupIsOff }
        guard completeThrough != nil, facts.hasOwnBackup else {
            return .needed
        }
        guard let recordings else { return .notChecked }
        return recordings.waiting > 0 ? .needed : .replaced(missing: recordings.missing)
    }

    package var offersOldMacsRemoval: Bool {
        guard case .replaced = oldMac else { return false }
        return true
    }

    package var hasDamagedRecords: Bool {
        !isUnreadable && !isLeavingCopy && (isOn || isTurningOff) && facts.deletes == .damaged
    }

    package var offersSignIn: Bool {
        guard !hasDamagedRecords, !isLeavingCopy else { return false }
        guard isOn || isTurningOff else {
            return facts.hasOldMacsBackup && (needsSignIn || isInOtherAccount)
        }
        return needsSignIn || stop == .signedOut || stop == .otherAccount
    }

    private var stopNow: BackupStop? {
        if needsSignIn { return .signedOut }
        return isRunning ? nil : stop
    }

    private var countsFrom: Date? {
        lastDoneAt ?? lastFinishedAt
            ?? (!isFinishDateUnknown ? turnedOnAt : unknownTooLong ? behindSince : nil)
    }

    private var hasStopped: Bool {
        isStale && (!isRunning || hasTriedTooLong)
            && (countsFrom != nil || problem != nil || unknownTooLong)
    }

    package var menuWarning: String? {
        if isUnreadable { return "Backup Needs Attention" }
        if hasDamagedRecords { return "Backup Has Stopped" }
        guard isOn, !isTurningOff else { return nil }
        if let stopNow, stopNow != .noConnection || !isBrieflyOffline {
            return "Backup Stopped: \(stopNow.menuReason)"
        }
        if isMissing { return "Backup Is Missing" }
        if hasStopped { return isRunning ? "Backup Is Taking Long" : "Backup Has Stopped" }
        if let recordingsStop, recordingsStop != .noConnection || areRecordingsLate {
            return "Recordings Stopped: \(recordingsStop.menuReason)"
        }
        if areRecordingsLate { return "Recordings Aren’t Backed Up" }
        switch facts.deletes {
        case .unknown, .notRecorded: return "Backup Is Incomplete"
        case .notSent where deletionProblem != nil: return "Backup Is Incomplete"
        default: break
        }
        if driveIsNearlyFull { return "Google Drive Is Almost Full" }
        return nil
    }

    package func firstLine(now: Date = Date()) -> String? {
        guard !hasDamagedRecords else { return Self.recordsAreDamaged }
        guard isOn, !isTurningOff, !isUnreadable else { return nil }
        if let stopNow {
            return Self.sentences(
                "Backup has stopped: \(stopNow.reason).",
                stopNow.isRetried ? Self.keepsTryingNote : nil,
                stopNow == .driveFull ? Self.madeRoomNote : nil,
                lastBackupLine
            )
        }
        if isMissing {
            return Self.sentences(
                lastBackupLine,
                isRunning ? nil : problem.map { reason($0, isRetried: isRetried) }
            )
        }
        if hasStopped {
            var time: String?
            if let date = countsFrom, date <= now {
                time = Self.days(from: date, to: now)
            }
            guard !isRunning else {
                return Self.sentences(
                    time.map { "No backup has finished for \($0)." },
                    lastBackupLine
                )
            }
            return Self.sentences(
                time.map { "Backup has stopped: no backup has finished for \($0)." }
                    ?? "Backup has stopped.",
                problem.map { reason($0, isRetried: isRetried) },
                lastBackupLine
            )
        }
        if let recordingsStop {
            return Self.sentences(
                "Video and audio have stopped going to Google Drive: \(recordingsStop.reason).",
                recordingsStop.isRetried ? Self.keepsTryingNote : nil,
                recordingsStop == .driveFull ? Self.madeRoomNote : nil,
                lastBackupLine
            )
        }
        if areRecordingsLate {
            let time = (behindSince ?? completeThrough).map { Self.days(from: $0, to: now) }
            return Self.sentences(
                "Some video and audio hasn’t reached Google Drive"
                    + "\(time.map { " for \($0)" } ?? "").",
                recordingsProblem.map { reason($0, isRetried: true) },
                lastBackupLine
            )
        }
        return nil
    }

    private var saysTheyAreLate: Bool {
        areRecordingsLate && stopNow == nil && !isMissing && !hasStopped && recordingsStop == nil
    }

    private static func days(from start: Date, to now: Date) -> String {
        let days = max(1, Int(now.timeIntervalSince(start) / 86_400))
        return "\(days) \(days == 1 ? "day" : "days")"
    }

    private static func sentences(_ parts: String?...) -> String {
        parts.compactMap { $0 }.joined(separator: " ")
    }

    package func lines(now: Date = Date()) -> [String] {
        guard !hasDamagedRecords else {
            return [
                Self.recordsAreDamaged, isTurningOff ? Self.leavingTheCopy : nil,
                Self.deletingTheCopyYourself, Self.experimental, isOn ? lastBackupLine : nil,
            ].compactMap { $0 }
        }
        return [headline(now: now), Self.experimental].compactMap { $0 } + details(now: now)
    }

    private func headline(now: Date) -> String? {
        guard isOn, !isTurningOff, !isUnreadable else { return nil }
        return firstLine(now: now) ?? lastBackupLine
    }

    private func details(now: Date) -> [String] {
        if isUnreadable {
            return [
                "Recall can’t read its backup settings, so no backup runs. If you delete something "
                    + "now, a restore could bring it back. Turn this off, then on again to fix it."
            ]
        }
        if isTurningOff {
            let lastTry = problem.map { ["Last try: \($0)"] } ?? []
            guard isLeavingCopy else {
                return [
                    "Turning off. No more backups are sent. Recall is still removing the last one "
                        + "from Google Drive."
                ] + lastTry
            }
            return [
                "Turning off. No more backups are sent. Recall removes nothing more from Google "
                    + "Drive, as you chose."
            ] + (isChoiceSaved ? [] : [Self.choiceIsNotSaved]) + lastTry
                + [BackupLeft.note, Self.deletingTheCopyYourself]
        }
        guard isOn else {
            return [Self.inShort]
                + (facts.mayHaveLeftACopy
                    ? [Self.mayHaveLeftACopy, Self.deletingTheCopyYourself]
                    : facts.hasLeftBackup
                        ? [BackupLeft.note, Self.deletingTheCopyYourself] : [])
                + oldMacLines
                + (offersSignIn
                    ? [needsSignIn ? Self.signInForOldRecordings : Self.signInToTheOtherAccount]
                    : [])
        }
        var lines: [String] = []
        if isRemovingOlderBackup { lines.append("Removing the older backup…") }
        if isRunning {
            lines.append("Backing up now…")
        } else if isAskedFor, isSendingRecordings, !isWaitingAfterFailure {
            lines.append("Your backup starts after the current upload.")
        }
        lines.append(completeThrough == nil ? Self.beforeTheFirst : Self.ifYouLoseThisMac)
        lines += missingLines
        lines += oldMacLines
        lines += [Self.olderBackupsLine(olderBackups)].compactMap { $0 }
        if facts.hasLeftBackup, !facts.hasOldMacsBackup {
            lines += [BackupLeft.note, Self.deletingTheCopyYourself]
        }
        lines += deletionLines
        lines += recordingLines
        lines += wordLines
        if let problem, !isRunning, !hasStopped, !isMissing || stopNow != nil,
            saysMoreThanTheStop(problem)
        {
            lines.append("Last try: " + reason(problem, isRetried: isRetried))
        }
        if driveIsNearlyFull, stopNow != .driveFull {
            lines.append("Google Drive is almost full. The next backup may not fit.")
        }
        return lines + [erasingLine]
    }

    package func howItWorks() -> [String] {
        guard !isTurningOff, !isUnreadable, !hasDamagedRecords else { return [] }
        guard isOn else { return [Self.whenOff, Self.whatWouldGo, Self.leavesToo] }
        var lines: [String] = []
        if let completeThrough, let lastFinishedAt,
            lastFinishedAt.timeIntervalSince(completeThrough) > 60 * 60
        {
            lines.append(
                "Your text and database were backed up again \(Self.time(lastFinishedAt)). Not all "
                    + "video and audio from then is there yet."
            )
        }
        if facts.deletes == .sent {
            lines.append(
                "Something that was deleted may still be in the last backup. The next one leaves it "
                    + "out, and a restore doesn’t bring it back."
            )
        }
        if waitsForDatabase, recordings?.waiting != 0 { lines.append(Self.databaseFirst) }
        return lines + [Self.whatGoes, erasingSteps]
    }

    private func saysMoreThanTheStop(_ problem: String) -> Bool {
        guard let stopNow else { return true }
        return stopNow == .driveFull && problem != DriveError.driveFull.description
    }

    private func reason(_ problem: String, isRetried: Bool) -> String {
        isRetried && !needsSignIn ? "\(problem) \(Self.keepsTryingNote)" : problem
    }

    private var lastBackupLine: String {
        if isFinishDateUnknown {
            return "Recall can’t tell when the last complete backup finished, because this Mac’s "
                + "clock was changed. It will make a new one."
        }
        if let completeThrough {
            return "Last complete backup: what Recall had saved by \(Self.time(completeThrough))."
        }
        if let lastFinishedAt {
            return "There’s no complete backup yet. Your text and database were backed up "
                + "\(Self.time(lastFinishedAt)), but not all video and audio is there."
        }
        if isMissing {
            return "The last backup is no longer complete on Google Drive, so there’s no backup "
                + "right now. Recall will make a new one."
        }
        return "There’s no complete backup yet."
    }

    private var oldMacLines: [String] {
        oldMac.text.map { [$0, Self.oldMacsBackup] } ?? []
    }

    private var deletionLines: [String] {
        switch facts.deletes {
        case .none, .damaged, .sent: return []
        case .notRecorded:
            return [
                "The backup is incomplete. Recall couldn’t note something that was deleted, so a "
                    + "backup can still hold it and a restore could bring it back. The next "
                    + "complete backup leaves it out."
            ]
        case .unknown:
            return [
                "The backup may be incomplete. Recall can’t tell if everything you deleted reached "
                    + "Google Drive, so a restore could bring some of it back."
            ]
        case .notSent:
            let problem = needsSignIn ? DriveError.signedOut.description : deletionProblem
            guard let problem else {
                return [
                    "The backup is incomplete until what you just deleted reaches Google Drive. "
                        + "Until then, a restore could bring it back."
                ]
            }
            return [
                "The backup is incomplete. Something you deleted hasn’t reached Google Drive, so a "
                    + "restore could bring it back. "
                    + reason(problem, isRetried: deletionIsRetried)
            ]
        }
    }

    private var recordingsLastTry: String? {
        guard let recordingsProblem, !saysTheyAreLate else { return nil }
        if let recordingsStop {
            guard recordingsStop == .driveFull, stopNow == nil,
                recordingsProblem != DriveError.driveFull.description
            else { return nil }
        }
        return "Last try to send video and audio: "
            + reason(recordingsProblem, isRetried: recordingsStop?.isRetried ?? true)
    }

    private var missingLines: [String] {
        switch recordings?.missing ?? savedMissing {
        case ...0: []
        case 1 where facts.keepsArchive:
            [
                "1 recording won’t play after a restore. It may be only in the older Google Drive "
                    + "archive, which this backup doesn’t include."
            ]
        case let missing where facts.keepsArchive:
            [
                "\(missing) recordings won’t play after a restore. They may be only in the older "
                    + "Google Drive archive, which this backup doesn’t include."
            ]
        case 1:
            [
                "1 recording won’t play after a restore. It’s missing or damaged on this Mac, and "
                    + "there’s no usable copy in this Google account. It may be in another account "
                    + "you used, its copy was deleted, or a storage limit removed it."
            ]
        case let missing:
            [
                "\(missing) recordings won’t play after a restore. They’re missing or damaged on "
                    + "this Mac, and there’s no usable copy in this Google account. They may be in "
                    + "another account you used, their copies were deleted, or a storage limit "
                    + "removed them."
            ]
        }
    }

    private var waitsForDatabase: Bool { lastFinishedAt == nil && !isFinishDateUnknown }

    private var recordingLines: [String] {
        let problem = [recordingsLastTry].compactMap { $0 }
        guard let recordings else {
            let unknown =
                "Recall hasn’t been able to check your recordings on Google Drive. Some may not be "
                + "there."
            if waitsForDatabase { return problem }
            let hasFailed = needsSignIn || couldNotCheckRecordings && !isSendingRecordings
            return [hasFailed ? unknown : Self.checkingRecordings] + problem
        }
        return [waitingLine(recordings.waiting)].compactMap { $0 } + problem
    }

    private func waitingLine(_ waiting: Int) -> String? {
        let hasOlder = facts.hasOldMacsBackup
        switch waiting {
        case ...0: return nil
        case 1:
            return
                (hasOlder
                ? "1 recording isn’t in this Mac’s own backup yet. If it was recorded on this Mac, "
                    + "it’s lost if you lose this Mac now."
                : "1 recording isn’t safely on Google Drive yet. If you lose this Mac now, it’s gone.")
                + (isSendingRecordings ? " Recall is sending it." : "")
        default:
            return
                (hasOlder
                ? "\(waiting) recordings aren’t in this Mac’s own backup yet. Any that were recorded "
                    + "on this Mac are lost if you lose it now."
                : "\(waiting) recordings aren’t safely on Google Drive yet. If you lose this Mac "
                    + "now, they’re gone.")
                + (isSendingRecordings ? " Recall is sending them." : "")
        }
    }

    private var wordLines: [String] {
        guard lastFinishedAt != nil else { return [] }
        switch clipsWithoutWordsInBackup {
        case nil:
            return [
                "Recall couldn’t count the sound clips that had no words when the last backup was "
                    + "made. A restore won’t add those words."
            ]
        case (...0)?: return []
        case 1?:
            return [
                "1 sound clip had no words yet when the last backup was made. A restore won’t add "
                    + "them."
            ]
        case let clips?:
            return [
                "\(clips) sound clips had no words yet when the last backup was made. A restore "
                    + "won’t add them."
            ]
        }
    }

    private var erasingLine: String {
        let first =
            switch facts.clipsWithoutWords {
            case nil:
                "Before you erase this Mac, wait: Recall couldn’t count the sound clips that still "
                    + "have no words. " + Self.whyWordsMatter
            case (...0)?: "Before you erase this Mac, follow the steps in \(Self.howItWorksTitle)."
            case 1?:
                "Before you erase this Mac, wait: 1 sound clip still has no words. "
                    + Self.whyWordsMatter
            case let clips?:
                "Before you erase this Mac, wait: \(clips) sound clips still have no words. "
                    + Self.whyWordsMatter
            }
        let steps = facts.clipsWithoutWords == 0 ? "" : " Then follow \(Self.howItWorksTitle)."
        return Self.sentences(
            "\(first)\(steps)",
            Self.videoWithoutAddress,
            Self.earlierRecordings(facts.earlierRecordings)
        )
    }

    package static func earlierRecordings(_ count: Int) -> String? {
        switch count {
        case ...0: nil
        case 1: "1 recording from an earlier history on this Mac isn’t in the backup either."
        default:
            "\(count) recordings from an earlier history on this Mac aren’t in the backup either."
        }
    }

    private var erasingSteps: String {
        "Before you erase this Mac, "
            + (facts.clipsWithoutWords == 0
                ? "" : "wait until every sound clip has its words. Then ")
            + "pause recording, choose Back Up Now, and wait until the last complete backup is from "
            + "after you paused."
    }

    private static func time(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }
}
