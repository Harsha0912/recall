import Foundation
import Testing

@testable import RecallDrive
@testable import RecallKit
@testable import RecallStorage

private let day = Date(timeIntervalSince1970: 1_800_000_000)
private let hour: TimeInterval = 60 * 60

private func on(_ change: (inout FullBackupStatus) -> Void = { _ in }) -> FullBackupStatus {
    var status = FullBackupStatus()
    status.isOn = true
    status.turnedOnAt = day
    status.lastFinishedAt = day
    status.completeThrough = day
    status.facts.clipsWithoutWords = 0
    change(&status)
    return status
}

private func shown(_ date: Date) -> String {
    date.formatted(date: .abbreviated, time: .shortened)
}

private func text(_ change: (inout FullBackupStatus) -> Void = { _ in }) -> String {
    on(change).lines(now: day).joined(separator: "\n")
}

@Suite struct FullBackupStatusTests {
    private func state(_ change: (inout FullBackupState) -> Void = { _ in }) -> FullBackupState {
        var state = FullBackupState(account: "a", lockedKeys: Data(), turnedOnAt: day)
        change(&state)
        return state
    }

    private func status(of state: FullBackupState, now: Date = day) -> FullBackupStatus {
        FullBackupStatus(state, isRunning: false, needsSignIn: false, now: now)
    }

    @Test func theExperimentalNoteComesFirstInEveryStateFromOnePlace() {
        let note = [FullBackupStatus.experimental].compactMap { $0 }
        var off = FullBackupStatus()
        #expect(Array(off.lines(now: day).prefix(note.count)) == note)
        off.isUnreadable = true
        #expect(Array(off.lines(now: day).prefix(note.count)) == note)
        #expect(Array(on().lines(now: day).dropFirst().prefix(note.count)) == note)
    }

    @Test func whileItIsOffTheAppSaysWhatIsNotSent() {
        var off = FullBackupStatus()
        #expect(
            off.lines(now: day)
                == [FullBackupStatus.experimental, FullBackupStatus.inShort].compactMap { $0 }
        )
        #expect(
            off.howItWorks() == [
                FullBackupStatus.whenOff, FullBackupStatus.whatWouldGo, FullBackupStatus.leavesToo,
            ]
        )
        #expect(off.menuWarning == nil)
        #expect(!off.offersSignIn)
        off.facts.hasOldMacsBackup = true
        #expect(off.lines(now: day).contains(FullBackupStatus.oldMacsBackup))
        #expect(!off.offersSignIn)
        off.needsSignIn = true
        #expect(off.offersSignIn)
        #expect(off.lines(now: day).contains(FullBackupStatus.signInForOldRecordings))
        #expect(!off.lines(now: day).joined().contains("stay on this Mac"))
        off.needsSignIn = false
        off.isInOtherAccount = true
        #expect(off.offersSignIn)
        #expect(off.lines(now: day).contains(FullBackupStatus.signInToTheOtherAccount))
        #expect(!off.lines(now: day).contains(FullBackupStatus.signInForOldRecordings))
        for word in ["screen text", "transcripts", "database", "settings", "video and audio"] {
            #expect(FullBackupStatus.whatGoes.contains(word))
            #expect(FullBackupStatus.whatWouldGo.contains(word))
        }
    }

    @Test func aCopyThatMayBeLeftIsSaidWhileTheBackupIsOff() {
        var off = FullBackupStatus()
        #expect(!off.lines(now: day).contains(FullBackupStatus.mayHaveLeftACopy))
        off.facts.mayHaveLeftACopy = true
        let lines = off.lines(now: day)
        #expect(lines.contains(FullBackupStatus.mayHaveLeftACopy))
        #expect(lines.contains(FullBackupStatus.deletingTheCopyYourself))
        #expect(FullBackupStatus.mayHaveLeftACopy.contains("may still be on Google Drive"))
        #expect(FullBackupStatus.mayHaveLeftACopy.contains("what you’ve deleted since"))
        #expect(!off.hasDamagedRecords && off.menuWarning == nil)
    }

    @Test func aBackupThatWasLeftBehindIsSaidOnAndOff() {
        var off = FullBackupStatus()
        off.facts.hasLeftBackup = true
        var both = on { $0.facts.hasLeftBackup = true }
        for lines in [off.lines(now: day), both.lines(now: day)] {
            #expect(lines.contains(BackupLeft.note))
            #expect(lines.contains(FullBackupStatus.deletingTheCopyYourself))
        }
        both.facts.hasOldMacsBackup = true
        #expect(!both.lines(now: day).contains(BackupLeft.note))
        #expect(!on { _ in }.lines(now: day).contains(BackupLeft.note))
    }

    @Test(arguments: [
        (0, nil), (1, "1 recording from an earlier history on this Mac isn’t"),
        (3, "3 recordings from an earlier history on this Mac aren’t"),
    ])
    func recordingsFromAnEarlierHistoryAreSaidBeforeErasing(count: Int, text: String?) throws {
        let lines = on { $0.facts.earlierRecordings = count }.lines(now: day)
        let last = try #require(lines.last)
        #expect(last.contains(FullBackupStatus.videoWithoutAddress))
        #expect(last.contains("earlier history") == (text != nil))
        if let text { #expect(last.contains(text)) }
    }

    @Test func theLastGoodBackupIsSaidWhileANewerOneFails() {
        let last = "Last complete backup: what Recall had saved by \(shown(day))."
        for change: (inout FullBackupStatus) -> Void in [
            { _ in }, { $0.isRunning = true }, { $0.problem = "Your Google Drive is full." },
            { $0.driveIsNearlyFull = true },
        ] {
            let lines = on(change).lines(now: day)
            #expect(lines.first == last)
            #expect(lines.contains(FullBackupStatus.ifYouLoseThisMac))
            #expect(on(change).howItWorks().contains(FullBackupStatus.whatGoes))
        }
        let none = on { status in
            status.lastFinishedAt = nil
            status.completeThrough = nil
        }
        #expect(none.lines(now: day).first == "There’s no complete backup yet.")
        #expect(none.howItWorks().contains(FullBackupStatus.databaseFirst))
    }

    @Test func untilTheFirstCompleteBackupTheLossIsSaid() {
        let loss =
            "If you lose this Mac now, anything that isn’t on Google Drive yet is lost. Something "
            + "you deleted while Recall couldn’t reach Google Drive can come back."
        for finished in [nil, day] {
            let lines = on { status in
                status.lastFinishedAt = finished
                status.completeThrough = nil
            }.lines(now: day)
            #expect(lines.contains(loss))
            #expect(!lines.contains(FullBackupStatus.ifYouLoseThisMac))
        }
        #expect(!on().lines(now: day).contains(loss))
    }

    @Test func aHealthyBackupSaysLittle() {
        let healthy = on { $0.recordings = RecordingsCount() }
        #expect(
            healthy.lines(now: day)
                == [
                    "Last complete backup: what Recall had saved by \(shown(day)).",
                    FullBackupStatus.experimental,
                    FullBackupStatus.ifYouLoseThisMac,
                    "Before you erase this Mac, follow the steps in How It Works. "
                        + FullBackupStatus.videoWithoutAddress,
                ].compactMap { $0 }
        )
        let more = healthy.howItWorks()
        #expect(more.dropLast() == [FullBackupStatus.whatGoes])
        #expect(more.last?.hasPrefix("Before you erase this Mac, pause recording") == true)
        #expect(FullBackupStatus.newerNote.contains("up to 5 minutes of video before it"))
    }

    @Test func videoWithoutAnAddressIsNamedInViewBesideTheErasingSteps() {
        let lost =
            "Browser video that Recall saved without an address isn’t in the backup and will be lost."
        for clips in [nil, 0, 1, 12] {
            let status = on { $0.facts.clipsWithoutWords = clips }
            #expect(
                status.lines(now: day).contains {
                    $0.hasPrefix("Before you erase this Mac, ") && $0.hasSuffix(lost)
                }
            )
            #expect(!status.howItWorks().joined().contains(lost))
            #expect(status.howItWorks().last?.contains("choose Back Up Now") == true)
        }
    }

    @Test func nothingIsHiddenWhileTheBackupIsBroken() {
        for change: (inout FullBackupStatus) -> Void in [
            { $0.isUnreadable = true }, { $0.facts.deletes = .damaged },
            { status in
                status.isOn = false
                status.isTurningOff = true
            },
        ] {
            #expect(on(change).howItWorks().isEmpty)
        }
    }

    @Test func aBackupIsCompleteOnlyOnceTheRecordingsAreThereToo() {
        let half = state { $0.lastFinishedAt = day }
        let said = status(of: half).lines(now: day).joined()
        #expect(said.contains("There’s no complete backup yet. Your text and database were backed"))
        #expect(said.contains("not all video and audio is there"))
        #expect(!said.contains("Last complete backup"))
        let earlier = day.addingTimeInterval(-5 * hour)
        let lagging = status(
            of: state {
                $0.lastFinishedAt = day
                $0.recordingsThrough = earlier
            }
        )
        #expect(
            lagging.lines(now: day).contains(
                "Last complete backup: what Recall had saved by \(shown(earlier))."
            )
        )
        #expect(lagging.howItWorks().contains { $0.contains("were backed up again \(shown(day))") })
        #expect(lagging.lines(now: day).contains(FullBackupStatus.ifYouLoseThisMac))
    }

    @Test(arguments: [
        (
            BackupStop.driveFull, "your Google Drive doesn’t have enough room",
            "Not Enough Room on Google Drive", true
        ),
        (.signedOut, "you’re not signed in to Google", "Not Signed In to Google", false),
        (.noConnection, "Recall can’t reach Google Drive", "No Connection to Google Drive", true),
        (
            .otherAccount, "you’re signed in to another Google account", "Other Google Account",
            false
        ),
    ])
    func aStopIsSaidFirstWithItsReasonAndTheLastBackup(
        _ stop: BackupStop,
        _ reason: String,
        _ menu: String,
        _ isRetried: Bool
    ) {
        let tries =
            (isRetried ? " Recall keeps trying." : "")
            + (stop == .driveFull ? " Made room? Choose Back Up Now." : "")
        let last = " Last complete backup: what Recall had saved by \(shown(day))."
        let stopped = on { $0.stop = stop }
        #expect(stopped.lines(now: day).first == "Backup has stopped: \(reason).\(tries)\(last)")
        #expect(stopped.menuWarning == "Backup Stopped: \(menu)")
        let never = on {
            $0.stop = stop
            $0.lastFinishedAt = nil
            $0.completeThrough = nil
        }
        let none = " There’s no complete backup yet."
        #expect(never.lines(now: day).first == "Backup has stopped: \(reason).\(tries)\(none)")
        let recordings = on { $0.recordingsStop = stop }
        #expect(
            recordings.lines(now: day).first
                == "Video and audio have stopped going to Google Drive: \(reason).\(tries)\(last)"
        )
        #expect(
            recordings.menuWarning == (stop == .noConnection ? nil : "Recordings Stopped: \(menu)")
        )
        let running = on {
            $0.stop = stop
            $0.isRunning = true
        }
        #expect(running.firstLine(now: day) == nil && running.menuWarning == nil)
        let signedOut = on { $0.needsSignIn = true }
        #expect(signedOut.firstLine(now: day)?.contains("not signed in to Google") == true)
    }

    @Test func keepsTryingIsSaidOnlyWhenItDoes() {
        let reason = "Last try: " + HistoryBackupError.copyNotClean.description
        func lines(_ isRetried: Bool, needsSignIn: Bool = false) -> [String] {
            on {
                $0.problem = HistoryBackupError.copyNotClean.description
                $0.isRetried = isRetried
                $0.needsSignIn = needsSignIn
            }.lines(now: day)
        }
        #expect(lines(true).contains(reason + " Recall keeps trying."))
        #expect(lines(false).contains(reason))
        #expect(!lines(true, needsSignIn: true).joined().contains("keeps trying"))
        let turningOff = status(
            of: state {
                $0.isTurningOff = true
                $0.problem = "Recall could not reach Google Drive."
                $0.problemIsRetried = true
            }
        )
        #expect(!turningOff.lines(now: day).joined().contains("keeps trying"))
        #expect(turningOff.lines(now: day).contains { $0.hasPrefix("Turning off.") })
        #expect(turningOff.menuWarning == nil)
    }

    @Test func aDeleteThatHasNotReachedDriveMakesTheBackupIncomplete() {
        let recent = text { $0.facts.deletes = .notSent }
        #expect(recent.contains("incomplete until what you just deleted reaches Google Drive"))
        #expect(recent.contains("a restore could bring it back"))
        let failed = on {
            $0.facts.deletes = .notSent
            $0.deletionProblem = "Recall could not reach Google Drive."
            $0.deletionIsRetried = true
        }
        let said = failed.lines(now: day).joined()
        #expect(said.contains("The backup is incomplete."))
        #expect(said.contains("could bring it back. Recall could not reach Google Drive. Recall"))
        #expect(failed.menuWarning == "Backup Is Incomplete")
        let signedOut = text {
            $0.facts.deletes = .notSent
            $0.deletionIsRetried = true
            $0.needsSignIn = true
        }
        #expect(signedOut.contains("Google Drive needs you to sign in again."))
        #expect(!signedOut.contains("keeps trying"))
        let unknown = on { $0.facts.deletes = .unknown }
        #expect(unknown.menuWarning == "Backup Is Incomplete")
        #expect(unknown.lines(now: day).joined().contains("may be incomplete"))
        let unrecorded = on { $0.facts.deletes = .notRecorded }
        #expect(unrecorded.menuWarning == "Backup Is Incomplete")
        #expect(
            unrecorded.lines(now: day).contains {
                $0.hasPrefix("The backup is incomplete.") && $0.contains("could bring it back")
                    && $0.contains("The next complete backup leaves it out.")
            }
        )
        let sent = on { $0.facts.deletes = .sent }
        #expect(sent.menuWarning == nil)
        #expect(!sent.lines(now: day).joined().contains("incomplete"))
        #expect(sent.howItWorks().contains { $0.contains("a restore doesn’t bring it back") })
    }

    @Test func noTimeIsNamedAfterTheLastBackup() {
        let later = day.addingTimeInterval(5 * hour)
        let status = status(
            of: state {
                $0.lastFinishedAt = day
                $0.recordingsThrough = later
            },
            now: later
        )
        let said = status.lines(now: later).joined()
        #expect(said.contains("Last complete backup: what Recall had saved by \(shown(day))."))
        #expect(!said.contains(shown(later)))
        #expect(!status.howItWorks().joined().contains(shown(later)))
    }

    @Test func aFinishedBackupDoesNotHideRecordingsThatAreNotThereYet() {
        func lines(_ recordings: RecordingsCount?) -> String {
            text { $0.recordings = recordings }
        }
        #expect(lines(nil).contains(FullBackupStatus.checkingRecordings))
        let failedCheck = text { $0.couldNotCheckRecordings = true }
        #expect(failedCheck.contains("hasn’t been able to check your recordings"))
        let again = text { status in
            status.couldNotCheckRecordings = true
            status.isSendingRecordings = true
        }
        #expect(again.contains(FullBackupStatus.checkingRecordings))
        let moving = text { status in
            status.recordings = .init(waiting: 7)
            status.isSendingRecordings = true
        }
        #expect(moving.contains("they’re gone. Recall is sending them."))
        #expect(
            lines(.init(waiting: 1)).contains(
                "1 recording isn’t safely on"
            )
        )
        let many = lines(.init(waiting: 2_900))
        #expect(many.contains("2900 recordings aren’t safely on"))
        let failed = on { $0.recordingsProblem = "Google Drive answered with HTTP 500." }
        let last = "Last try to send video and audio: Google Drive answered with HTTP 500."
        #expect(failed.lines(now: day).contains(last + " Recall keeps trying."))
        #expect(failed.firstLine(now: day) == nil && failed.menuWarning == nil)
        let room = FullBackupError.driveNearlyFull(needed: 2_000_000_000, free: 1_000_000_000)
        let tight = on {
            $0.recordingsProblem = room.description
            $0.recordingsStop = .driveFull
        }
        #expect(tight.firstLine(now: day)?.contains("doesn’t have enough room") == true)
        #expect(
            tight.lines(now: day).contains(
                "Last try to send video and audio: \(room.description) Recall keeps trying."
            )
        )
        #expect(
            lines(.init(missing: 12)).contains(
                "12 recordings won’t play after a restore"
            )
        )
        #expect(text { $0.savedMissing = 1 }.contains("1 recording won’t play after a restore."))
    }

    @Test func recordingsAreNotCalledSafeOnceTheSignInHasEnded() {
        for needsSignIn in [false, true] {
            let status = FullBackupStatus(
                state { $0.lastFinishedAt = day },
                isRunning: false,
                needsSignIn: needsSignIn,
                recordings: RecordingsCount(),
                now: day
            )
            #expect((status.recordings == nil) == needsSignIn)
            let said = status.lines(now: day).joined()
            #expect(said.contains("hasn’t been able to check your recordings") == needsSignIn)
            #expect(status.offersSignIn == needsSignIn)
        }
    }

    @Test func anotherAccountFoundByTheRecordingsStopsTheWholeBackup() {
        let status = FullBackupStatus(
            state { state in
                state.lastFinishedAt = day
                state.recordingsProblem = FullBackupError.otherAccount.description
                state.recordingsStop = .otherAccount
            },
            isRunning: false,
            needsSignIn: false,
            now: day
        )
        #expect(status.menuWarning == "Backup Stopped: Other Google Account")
        #expect(status.offersSignIn)
    }

    private func restored(
        isOn: Bool = true,
        completeThrough: Date? = day,
        recordings: RecordingsCount? = RecordingsCount()
    ) -> FullBackupStatus {
        on { status in
            status.isOn = isOn
            status.completeThrough = completeThrough
            status.recordings = recordings
            status.facts.hasOldMacsBackup = true
        }
    }

    @Test func withoutAnOldMacNothingIsSaidAboutOne() {
        let status = on { $0.recordings = RecordingsCount() }
        #expect(status.oldMac == .none && status.oldMac.text == nil)
        #expect(!status.offersOldMacsRemoval)
        #expect(!text().contains("old Mac’s"))
    }

    @Test func theOldMacIsNeededUntilThisMacHasEveryCopy() {
        let cases: [(FullBackupStatus, OldMacsBackup, String)] = [
            (
                restored(completeThrough: nil, recordings: nil), .needed,
                "This Mac’s own backup isn’t complete yet."
            ),
            (
                restored(completeThrough: nil), .needed,
                "This Mac’s own backup isn’t complete yet."
            ),
            (
                restored(completeThrough: nil, recordings: .init(waiting: 1)), .needed,
                "This Mac’s own backup isn’t complete yet."
            ),
            (
                restored(recordings: .init(waiting: 40)), .needed,
                "This Mac’s own backup isn’t complete yet."
            ),
            (restored(recordings: nil), .notChecked, "Recall hasn’t checked yet"),
        ]
        for (status, expected, words) in cases {
            #expect(status.oldMac == expected)
            #expect(!status.offersOldMacsRemoval)
            let said = status.lines(now: day).joined(separator: "\n")
            #expect(
                said.contains(
                    "If you have an old Mac, keep it too. \(FullBackupStatus.quitOldMac) \(words)"
                )
            )
            #expect(said.contains(FullBackupStatus.oldMacsBackup))
            #expect(!said.contains("backup can go"))
        }
    }

    @Test func withAnOlderBackupOnlyThisMacsOwnRecordingsAreCalledLost() {
        let many = restored(recordings: .init(waiting: 412)).lines(now: day)
        #expect(
            many.contains(
                "412 recordings aren’t in this Mac’s own backup yet. Any that were recorded on this "
                    + "Mac are lost if you lose it now."
            )
        )
        let one = restored(recordings: .init(waiting: 1)).lines(now: day)
        #expect(
            one.contains(
                "1 recording isn’t in this Mac’s own backup yet. If it was recorded on this Mac, "
                    + "it’s lost if you lose this Mac now."
            )
        )
        #expect(!(many + one).joined().contains("safely on Google Drive"))
    }

    @Test func theOldMacsBackupCanGoOnceThisMacHasItsOwn() {
        let done = restored()
        #expect(done.oldMac == .replaced(missing: 0) && done.offersOldMacsRemoval)
        let said = done.lines(now: day).joined()
        #expect(said.contains("This Mac now has its own complete backup."))
        #expect(said.contains(FullBackupStatus.oldMacsBackup))
        #expect(!said.contains("Keep the older") && !said.contains("keep that Mac"))
        let holes = restored(recordings: .init(missing: 3))
        #expect(holes.oldMac == .replaced(missing: 3) && holes.offersOldMacsRemoval)
        let warned = holes.lines(now: day).joined()
        #expect(warned.contains("keep that Mac. If Recall there is still sending recordings, let"))
        #expect(warned.contains("Then turn off Open at Login and quit Recall there, because"))
        for text in [said, warned] { #expect(text.contains("the backup you restored isn’t in")) }
    }

    @Test func withTheBackupOffTheOldMacsBackupIsAllThereIs() {
        let off = restored(isOn: false)
        #expect(off.oldMac == .backupIsOff && !off.offersOldMacsRemoval)
        let said = off.lines(now: day).joined()
        #expect(said.contains("play only while they’re in that backup."))
        #expect(said.contains("can delete them from that backup. \(FullBackupStatus.quitOldMac)"))
        var turningOff = restored()
        turningOff.isTurningOff = true
        #expect(turningOff.oldMac == .backupIsOff && !turningOff.offersOldMacsRemoval)
    }

    @Test func anOlderBackupThatThisHistoryDidNotMakeIsSaid() {
        #expect(!text().contains("other Recall backup"))
        let one = status(
            of: state {
                $0.lastFinishedAt = day
                $0.olderBackups = [UUID()]
            }
        ).lines(now: day).joined()
        #expect(one.contains("Another Recall backup is on Google Drive."))
        #expect(one.contains("can still hold something you deleted here"))
        #expect(text { $0.olderBackups = 2 }.contains("2 other Recall backups are on Google Drive"))

        #expect(FullBackupStatus.leftAfterTurningOff(0, older: 0) == nil)
        let older = FullBackupStatus.leftAfterTurningOff(1, older: 1)
        #expect(older?.contains("Another Recall backup") == true)
        #expect(older?.contains("One other") == false)
        let other = FullBackupStatus.leftAfterTurningOff(1, older: 0)
        #expect(other?.hasPrefix("One other Recall backup is still") == true)
        let both = FullBackupStatus.leftAfterTurningOff(3, older: 1)
        #expect(both?.contains("Another Recall backup") == true)
        #expect(both?.contains("2 other Recall backups are still") == true)
    }

    @Test func missingRecordingsAreSaidRightAfterTheLastBackup() throws {
        for count in [nil, RecordingsCount(missing: 7)] {
            let lines = FullBackupStatus(
                state { state in
                    state.lastFinishedAt = day
                    state.recordingsThrough = day
                    state.recordingsMissing = 7
                },
                isRunning: false,
                needsSignIn: false,
                recordings: count,
                now: day
            ).lines(now: day)
            let last = try #require(lines.firstIndex { $0.hasPrefix("Last complete backup:") })
            let note = try #require(lines.firstIndex(of: FullBackupStatus.ifYouLoseThisMac))
            #expect(last == 0)
            #expect(lines[note + 1].hasPrefix("7 recordings won’t play after a restore."))
            #expect(lines.filter { $0.contains("won’t play") }.count == 1)
        }
    }

    @Test func recordingsWithAnUnknownTimeAreNotCalledComplete() {
        let status = status(
            of: state {
                $0.lastFinishedAt = day
                $0.recordingsThrough = day.addingTimeInterval(hour)
            }
        )
        #expect(status.lastFinishedAt == day && status.completeThrough == nil)
        #expect(status.lines(now: day).joined().contains("because this Mac’s clock was changed"))
    }

    @Test func questionsSayWhatWouldBeLost() {
        for error in [
            FullBackupError.onlyOnDrive(1), .onlyOnDrive(4),
            .oldMacHoldsMore(OlderBackupExtras(others: .init(finished: [UUID()]))), holding(1),
            holding(5),
            .oldMacHoldsMore(OlderBackupExtras(sentAgain: ["a": "1"], removed: 2)),
        ] {
            #expect(error.isAQuestion)
            #expect(error.description.contains("Google Drive"))
        }
        #expect(holding(5).description.contains("5 recordings that aren't in this history"))
        #expect(!holding(5).description.contains("already removed"))
        for error in [
            holding(1), holding(5),
            .oldMacHoldsMore(OlderBackupExtras(others: .init(finished: [UUID()]))),
        ] {
            #expect(error.description.contains("the only cop"))
        }
        #expect(!FullBackupError.otherAccount.isAQuestion)
        let left = FullBackupStatus.leftAfterTurningOff(0, older: 0, recordings: 3)
        #expect(left?.contains("3 recordings on Google Drive belong to another") == true)
    }

    private func holding(_ count: Int) -> FullBackupError {
        let recordings = (0..<count).map { ("sound \($0)", "id") }
        return .oldMacHoldsMore(
            OlderBackupExtras(recordings: Dictionary(uniqueKeysWithValues: recordings))
        )
    }

    @Test func aLateQuestionSaysWhatIsGoneAndWhatOnlyCameBack() {
        let again = OlderBackupExtras(sentAgain: ["a": "1", "b": "2"], removed: 3).question
        #expect(again.hasPrefix("Recall already removed 3 recordings from the older backup"))
        #expect(again.contains("2 recordings were sent to it again. This history has them too"))
        #expect(!again.contains("aren't in this history") && !again.contains("the only cop"))
        let unfinished = OlderBackupExtras(others: .init(unfinished: [UUID()])).question
        #expect(unfinished.contains("parts of a backup that isn't complete"))
        #expect(!unfinished.contains("the only cop"))
        let both = OlderBackupExtras(
            others: .init(finished: [UUID()]),
            recordings: ["c": "3"],
            sentAgain: ["a": "1"],
            removed: 1
        ).question
        for part in [
            "already removed 1 recording from", "has 1 recording that isn't in this history",
            "1 recording was sent to it again. This history has it too",
            "updated after this history",
            "These may be the only copies",
        ] {
            #expect(both.contains(part), "\(part)")
        }
    }

    @Test func theAppSaysWhatGoogleSeesWhetherItIsOnOrOff() {
        #expect(FullBackupStatus.whatGoogleSees.contains("when something is deleted"))
        for lines in [FullBackupStatus().howItWorks(), on().howItWorks()] {
            #expect(lines.contains { $0.contains(FullBackupStatus.whatGoogleSees) })
        }
    }

    @Test func theAppSaysThatItOnlyCopies() {
        let only = "This backup removes nothing from this Mac."
        #expect(FullBackupStatus.whatGoes.contains(only))
        #expect(FullBackupStatus.leavesToo.contains(only))
        #expect(FullBackupStatus.leavesToo.contains("deleted from this backup too"))
        #expect(!text().contains("Keep old video"))
    }

    @Test func clipsWithoutWordsAreCountedBeforeErasing() {
        #expect(!text().contains("sound clip"))
        #expect(!text { $0.facts.clipsWithoutWords = 0 }.contains("sound clip"))
        #expect(text { $0.facts.clipsWithoutWords = 1 }.contains("1 sound clip still has no words"))
        let many = text { $0.facts.clipsWithoutWords = 12 }
        #expect(many.contains("wait: 12 sound clips still have no words"))
        let uncounted = text { $0.facts.clipsWithoutWords = nil }
        #expect(uncounted.contains("wait: Recall couldn’t count the sound clips"))
        #expect(many.contains("that has none yet. Then follow How It Works."))
        #expect(many.contains(FullBackupStatus.whyWordsMatter))
        #expect(uncounted.contains("that has none yet. Then follow How It Works."))
        for clips in [nil, 12] {
            let steps = on { $0.facts.clipsWithoutWords = clips }.howItWorks().last
            #expect(steps?.contains("Then pause recording, choose Back Up Now") == true)
        }
    }

    @Test func clipsWithoutWordsInTheLastBackupAreSaidUntilTheNextOne() {
        func said(_ clips: Int?, finished: Date? = day) -> String {
            status(
                of: state { state in
                    state.lastFinishedAt = finished
                    state.clipsWithoutWords = clips
                }
            ).lines(now: day).joined(separator: "\n")
        }
        #expect(said(1).contains("1 sound clip had no words yet when the last backup was made."))
        #expect(said(4).contains("4 sound clips had no words yet when the last backup was made."))
        for none in [said(0), said(nil, finished: nil), said(4, finished: nil)] {
            #expect(!none.contains("when the last backup was made"))
        }
        #expect(said(nil).contains("couldn’t count the sound clips that had no words when the"))
    }

    @Test func recordingsInTheOlderArchiveAreNotCalledDeleted() {
        for count in [1, 9] {
            let said = text { status in
                status.recordings = .init(missing: count)
                status.facts.keepsArchive = true
            }
            #expect(said.contains("only in the older Google Drive archive"))
            #expect(!said.contains("deleted.") && !said.contains("another account"))
        }
    }

    @Test func recordingsThatNeverFinishAreSaidAfterThreeDays() {
        let problem = "Google Drive answered with HTTP 500."
        func late(
            hours: Double,
            complete: Bool = true,
            problem: String? = "Google Drive answered with HTTP 500.",
            moved: Bool = false
        ) -> (status: FullBackupStatus, now: Date) {
            let now = day.addingTimeInterval(hours * hour)
            let state = state { state in
                state.lastFinishedAt = now
                state.recordingsThrough = complete ? day : nil
                state.recordingsProblem = problem
            }
            return (
                FullBackupStatus(
                    state,
                    isRunning: false,
                    needsSignIn: false,
                    recordingsMoved: moved,
                    now: now
                ), now
            )
        }
        for (complete, moved) in [(true, false), (true, true), (false, false)] {
            let (status, now) = late(hours: 97, complete: complete, moved: moved)
            #expect(status.menuWarning == "Recordings Aren’t Backed Up")
            let first = status.firstLine(now: now)
            #expect(
                first?.hasPrefix("Some video and audio hasn’t reached Google Drive for 4") == true
            )
            #expect(first?.contains("\(problem) Recall keeps trying.") == true)
            #expect(status.lines(now: now).filter { $0.contains(problem) }.count == 1)
        }
        for (status, now) in [
            late(hours: 97, complete: false, moved: true), late(hours: 48),
            late(hours: 97, problem: nil),
        ] {
            #expect(status.menuWarning == nil && status.firstLine(now: now) == nil)
        }
    }

    @Test func afterAClearedDateTheWarningsCountFromTheClearing() {
        func status(
            hours: Double,
            finished: Bool = true,
            problem: String? = "Google Drive answered with HTTP 500.",
            waiting: Int = 0
        ) -> FullBackupStatus {
            let now = day.addingTimeInterval(hours * hour)
            return FullBackupStatus(
                state { state in
                    state.datesClearedAt = day.addingTimeInterval(hour)
                    state.lastFinishedAt = finished ? now : nil
                    state.recordingsProblem = problem
                },
                isRunning: false,
                needsSignIn: false,
                recordings: RecordingsCount(waiting: waiting),
                recordingsMoved: true,
                recordingsRoundAt: now,
                now: now
            )
        }
        for late in [status(hours: 98), status(hours: 98, problem: nil, waiting: 2)] {
            #expect(late.menuWarning == "Recordings Aren’t Backed Up")
            let first = late.firstLine(now: day.addingTimeInterval(98 * hour))
            #expect(
                first?.hasPrefix("Some video and audio hasn’t reached Google Drive for 4 days.")
                    == true
            )
        }
        for early in [
            status(hours: 72), status(hours: 72, problem: nil, waiting: 2),
            status(hours: 98, problem: nil), status(hours: 72, finished: false),
        ] {
            #expect(early.menuWarning == nil)
        }
        let stopped = status(hours: 98, finished: false, problem: nil)
        #expect(stopped.menuWarning == "Backup Has Stopped")
        #expect(
            stopped.firstLine(now: day.addingTimeInterval(98 * hour))?
                .contains("no backup has finished for 4 days") == true
        )
    }

    @Test func aDateAheadThatCannotBeClearedStillWarns() {
        let ahead = state { $0.lastFinishedAt = day.addingTimeInterval(500 * hour) }
        #expect(status(of: ahead).menuWarning == "Backup Has Stopped")
        #expect(status(of: ahead).firstLine(now: day)?.hasPrefix("Backup has stopped. ") == true)
    }

    @Test func aStartInTheFutureDoesNotSilenceARecordingProblem() {
        let ahead = day.addingTimeInterval(500 * hour)
        let status = status(
            of: state { state in
                state.turnedOnAt = ahead
                state.lastFinishedAt = day
                state.recordingsProblem = "Google Drive answered with HTTP 500."
            }
        )
        #expect(status.menuWarning == "Recordings Aren’t Backed Up")
        #expect(
            status.firstLine(now: day)?
                .hasPrefix("Some video and audio hasn’t reached Google Drive. ") == true
        )
    }

    @Test func recordingsThatWaitThreeDaysAreSaidAfterAFinishedRound() {
        func late(
            waiting: Int = 5,
            roundAfter hours: Double?,
            complete: Bool = true,
            moved: Bool = false
        ) -> FullBackupStatus {
            let now = day.addingTimeInterval(97 * hour)
            return FullBackupStatus(
                state { state in
                    state.lastFinishedAt = now
                    state.recordingsThrough = complete ? day : nil
                },
                isRunning: false,
                needsSignIn: false,
                recordings: RecordingsCount(waiting: waiting),
                recordingsMoved: moved,
                recordingsRoundAt: hours.map { day.addingTimeInterval($0 * hour) },
                now: now
            )
        }
        for status in [
            late(roundAfter: 97), late(roundAfter: 97, moved: true),
            late(roundAfter: 97, complete: false),
        ] {
            #expect(status.menuWarning == "Recordings Aren’t Backed Up")
            let first = status.firstLine(now: day.addingTimeInterval(97 * hour))
            #expect(
                first?.hasPrefix("Some video and audio hasn’t reached Google Drive for 4") == true
            )
        }
        for status in [
            late(roundAfter: nil), late(roundAfter: 1), late(waiting: 0, roundAfter: 97),
            late(roundAfter: 97, complete: false, moved: true),
        ] {
            #expect(status.menuWarning == nil && !status.areRecordingsLate)
        }
    }

    @Test func aBackupThatWaitsAfterAFailureIsNotCalledNext() {
        func said(failed: Date?) -> String {
            var waiting = status(
                of: state { state in
                    state.lastFinishedAt = day
                    state.isAskedFor = true
                    state.failedAt = failed
                    state.failures = 1
                }
            )
            waiting.isSendingRecordings = true
            return waiting.lines(now: day).joined()
        }
        let next = "Your backup starts after the current upload."
        #expect(said(failed: nil).contains(next))
        #expect(!said(failed: day.addingTimeInterval(-60)).contains(next))
        #expect(said(failed: day.addingTimeInterval(-2 * hour)).contains(next))
    }

    @Test func aShortTimeOfflineIsOnlySaidInSettings() {
        for (failures, menu) in [
            (1, nil), (2, nil), (3, "Backup Stopped: No Connection to Google Drive"),
        ] as [(Int, String?)] {
            let status = status(
                of: state { state in
                    state.lastFinishedAt = day
                    state.stop = .noConnection
                    state.failures = failures
                }
            )
            #expect(status.menuWarning == menu)
            #expect(status.firstLine(now: day)?.hasPrefix("Backup has stopped:") == true)
        }
    }

    @Test func whatRecallIsDoingIsSaid() {
        #expect(text { $0.isRunning = true }.contains("Backing up now…"))
        #expect(text { $0.isRemovingOlderBackup = true }.contains("Removing the older backup…"))
        let waits = "Your backup starts after the current upload."
        for (asked, sending) in [(true, true), (true, false), (false, true)] {
            let said = text { status in
                status.isAskedFor = asked
                status.isSendingRecordings = sending
            }
            #expect(said.contains(waits) == (asked && sending))
        }
    }

    @Test func damagedRecordsAreSaidFirstAndNeverRetried() {
        for isTurningOff in [false, true] {
            let damaged = on { status in
                status.isOn = !isTurningOff
                status.isTurningOff = isTurningOff
                status.needsSignIn = true
                status.stop = .noConnection
                status.problem = HistoryBackupError.tablesDamaged.description
                status.isRetried = true
                status.facts.deletes = .damaged
            }
            let lines = damaged.lines(now: day)
            #expect(lines.first == FullBackupStatus.recordsAreDamaged)
            #expect(lines.contains(FullBackupStatus.deletingTheCopyYourself))
            #expect(lines.contains(FullBackupStatus.leavingTheCopy) == isTurningOff)
            #expect(!lines.joined().contains("keeps trying"))
            #expect(!lines.joined().contains("may be incomplete"))
            #expect(!lines.joined().contains("Choose Back Up Now"))
            #expect(damaged.menuWarning == "Backup Has Stopped")
            #expect(damaged.hasDamagedRecords && !damaged.offersSignIn)
        }
        let unknown = on { $0.facts.deletes = .unknown }
        #expect(!unknown.hasDamagedRecords)
        #expect(!unknown.lines(now: day).contains(FullBackupStatus.recordsAreDamaged))
    }

    @Test func aBackupThatIsGoneIsNotCalledABackup() {
        let gone = status(of: state { $0.missingSince = day })
        #expect(gone.menuWarning == "Backup Is Missing")
        let lines = gone.lines(now: day).joined()
        #expect(lines.contains("there’s no backup right now"))
        #expect(!lines.contains("Last complete backup"))
        let failing = status(
            of: state { state in
                state.missingSince = day
                state.problem = HistoryBackupError.copyNotClean.description
                state.problemIsRetried = true
            }
        ).lines(now: day)
        let reason = "\(HistoryBackupError.copyNotClean.description) Recall keeps trying."
        #expect(failing.first?.hasSuffix(reason) == true)
        #expect(failing.filter { $0.contains(reason) }.count == 1)
    }

    @Test func aFinishDateInTheFutureCountsAsUnknown() {
        let status = status(of: state { $0.lastFinishedAt = day.addingTimeInterval(hour) })
        #expect(status.lastFinishedAt == nil)
        #expect(status.menuWarning == "Backup Has Stopped")
        var failing = status
        failing.problem = "Recall could not finish."
        #expect(failing.menuWarning == "Backup Has Stopped")
        #expect(failing.firstLine(now: day)?.hasPrefix("Backup has stopped. Recall") == true)
        let lines = status.lines(now: day).joined()
        #expect(lines.contains("can’t tell when the last complete backup finished"))
        #expect(!lines.contains("No backup has finished for"))
    }

    @Test func threeDaysOfTryingAreSaidAlsoWhileABackupRuns() {
        func running(tryingFor hours: Double, awayBefore: Double = 0) -> (FullBackupStatus, Date) {
            let started = day.addingTimeInterval((24 + awayBefore) * hour)
            let now = started.addingTimeInterval(hours * hour)
            let status = FullBackupStatus(
                state { state in
                    state.lastFinishedAt = day
                    state.recordingsThrough = day
                    state.tryingSince = started
                    state.problem = "An earlier try failed."
                },
                isRunning: true,
                needsSignIn: false,
                now: now
            )
            return (status, now)
        }
        for (status, now) in [running(tryingFor: 72), running(tryingFor: 1, awayBefore: 500)] {
            #expect(status.menuWarning == nil && status.firstLine(now: now) == nil)
        }
        let (late, now) = running(tryingFor: 73)
        #expect(late.menuWarning == "Backup Is Taking Long")
        var ended = late
        ended.isRunning = false
        #expect(ended.menuWarning == "Backup Has Stopped")
        let lines = late.lines(now: now)
        #expect(
            lines.first
                == "No backup has finished for 4 days. "
                + "Last complete backup: what Recall had saved by \(shown(day))."
        )
        #expect(lines.contains("Backing up now…"))
        #expect(!lines.joined().contains("An earlier try failed."))
    }

    @Test func aFirstBackupThatTakesMoreThanThreeDaysIsSaid() {
        let now = day.addingTimeInterval(73 * hour)
        let status = FullBackupStatus(
            state { $0.tryingSince = day },
            isRunning: true,
            needsSignIn: false,
            now: now
        )
        #expect(status.menuWarning == "Backup Is Taking Long")
        #expect(
            status.firstLine(now: now)
                == "No backup has finished for 3 days. There’s no complete backup yet."
        )
    }

    @Test func theDaysCountFromTheEndOfALongBackup() {
        func status(hours: Double, trying: Double? = nil) -> (FullBackupStatus, Date) {
            let now = day.addingTimeInterval(hours * hour)
            let status = FullBackupStatus(
                state { state in
                    state.lastFinishedAt = day
                    state.lastDoneAt = day.addingTimeInterval(96 * hour)
                    state.tryingSince = trying.map { day.addingTimeInterval($0 * hour) }
                },
                isRunning: trying != nil,
                needsSignIn: false,
                now: now
            )
            return (status, now)
        }
        #expect(status(hours: 97).0.menuWarning == nil)
        #expect(status(hours: 168, trying: 97).0.menuWarning == nil)
        let (late, now) = status(hours: 170, trying: 97)
        #expect(late.firstLine(now: now)?.hasPrefix("No backup has finished for 3 days.") == true)
        #expect(status(hours: 169).0.menuWarning == "Backup Has Stopped")
    }

    @Test func aWrongClockNeverCountsAsThreeDaysOfTrying() {
        var state = state { $0.tryingSince = day.addingTimeInterval(500 * hour) }
        #expect(!state.hasTriedTooLong(now: day))
        state.noteTry(at: day)
        #expect(state.tryingSince == day)
        state.noteTry(at: day.addingTimeInterval(hour))
        #expect(state.tryingSince == day)
        state.lastFinishedAt = day
        let ahead = day.addingTimeInterval(500 * hour)
        let now = day.addingTimeInterval(80 * hour)
        state.lastDoneAt = ahead
        state.tryingSince = ahead
        #expect(state.isStale(now: now) && state.doneAt(now: now) == day)
        #expect(status(of: state, now: now).isFinishDateUnknown == false)
        state.forgetDatesAhead(now: now)
        #expect(state.lastDoneAt == now && state.tryingSince == now)
        #expect(state.lastFinishedAt == day && state.datesClearedAt == nil)
        #expect(!state.isStale(now: now) && state.isStale(now: ahead))
    }

    @Test func aBackupThatStoppedOrADriveThatFillsUpIsSaid() {
        let stopped = on { $0.isStale = true }
        #expect(stopped.menuWarning == "Backup Has Stopped")
        #expect(
            stopped.lines(now: day.addingTimeInterval(97 * hour)).first
                == "Backup has stopped: no backup has finished for 4 days. "
                + "Last complete backup: what Recall had saved by \(shown(day))."
        )
        let full = on { $0.driveIsNearlyFull = true }
        #expect(full.menuWarning == "Google Drive Is Almost Full")
        #expect(full.lines(now: day).contains { $0.contains("almost full") })
        #expect(on { $0.isUnreadable = true }.menuWarning != nil)
        #expect(on().menuWarning == nil)
    }
}

@Suite struct RestoreTextTests {
    private let restored = RestoredHistory(madeAt: day, bytes: 1, deletionsReplayed: 2)
    private let unlocked = RestoredHistory(madeAt: nil, bytes: 1)

    @Test func aRestoreSaysThatOnlySentDeletesWereApplied() {
        for replayed in [0, 2] {
            let text = RestoreText.result(
                RestoredHistory(madeAt: day, bytes: 1, deletionsReplayed: replayed)
            )
            #expect(text.contains("Only deletes that reached Google Drive were applied."))
            #expect(!text.contains("stays deleted"))
        }
        #expect(!RestoreText.result(unlocked).contains("deletes"))
    }

    @Test func aRestoreSaysThatWhatWasExcludedHereMayBeMissing() {
        let text = RestoreText.result(restored)
        #expect(
            text.contains("check Never Recorded and Hidden from AI in Settings before you record")
        )
        #expect(!RestoreText.result(unlocked).contains("Never Recorded"))
    }

    @Test func aDeletionThatMayStayInTheBackupIsNotClean() {
        var report = DeletionReport(records: DeletedRecords(moments: 3, purged: true))
        #expect(report.isClean)
        report.records.backupCannotBeReached = true
        #expect(!report.isClean && report.summary.contains("may still be in your backup"))
    }

    @Test func recordingsAreSaidToPlayOnlyAfterTheyWereCounted() {
        #expect(!RestoreText.recordings(restored, notPlaying: nil).contains("plays from there"))
        #expect(RestoreText.recordings(restored, notPlaying: nil).contains("couldn’t check"))
        #expect(RestoreText.recordings(restored, notPlaying: 0).contains("plays from there"))
        #expect(RestoreText.recordings(restored, notPlaying: 1).contains("1 recording won’t play"))
        #expect(RestoreText.recordings(restored, notPlaying: 7).contains("7 recordings won’t play"))
        #expect(
            RestoreText.recordings(unlocked, notPlaying: 0).contains("on this Mac or has a copy")
        )
    }

    @Test func aRestoreSaysWhichWordsAndVideoAreMissing() {
        #expect(RestoreText.result(restored).contains("Up to 5 minutes of video before that"))
        #expect(RestoreText.result(restored).contains("recorded after that isn’t in it."))
        #expect(!RestoreText.result(unlocked).contains("5 minutes"))
        for history in [restored, unlocked] {
            #expect(RestoreText.withoutWords(history, 0) == nil)
            #expect(RestoreText.withoutWords(history, nil)?.contains("couldn’t count") == true)
            for (count, start) in [
                (1, "1 sound clip in this history"), (6, "6 sound clips in this history"),
            ] {
                let said = RestoreText.withoutWords(history, count)
                #expect(said?.hasPrefix(start) == true)
                #expect(said?.contains("won’t add them") == (history.madeAt != nil))
            }
        }
    }

    @Test func recordingsThatWillNotPlaySayWhereTheyMayBe() {
        let many = RestoreText.recordings(restored, notPlaying: 12)
        #expect(
            many.hasPrefix(
                "12 recordings won’t play, because this backup has no usable copy of them."
            )
        )
        #expect(
            many.contains(
                "If you used the older Google Drive setting, they may still be in its archive."
            )
        )
        for count in [1, 12] {
            for history in [restored, unlocked] {
                let said = RestoreText.recordings(history, notPlaying: count)
                #expect(said.contains("A storage limit may have removed"))
                #expect(said.contains("older Google Drive setting"))
                #expect(!said.contains("no usable copy on Google Drive"))
            }
        }
    }

    @Test func aRestoreSaysThatTheOldBackupStays() {
        #expect(FullBackupStatus.quitOldMac.contains("turn off Open at Login and quit it."))
        #expect(FullBackupStatus.quitOldMac.contains("can’t fix it, don’t wait."))
        #expect(FullBackupStatus.quitOldMac.contains("If that Mac is off, leave it off."))
        #expect(FullBackupStatus.quitOldMac.contains("quit there, don’t open it again"))
        #expect(FullBackupStatus.quitOldMac.contains("If it opens anyway, quit it."))
        #expect(FullBackupStatus.quitOldMac.contains("Settings > General, under Login Items"))
        let said = RestoreText.oldMacsBackup
        #expect(said.contains("Keep it until Settings → Storage says this Mac has its own"))
        #expect(said.contains(FullBackupStatus.quitOldMac))
        #expect(RestoreText.backingUp(isFromDrive: true).contains(FullBackupStatus.quitOldMac))
        #expect(
            RestoreText.backingUp(isFromDrive: false)
                .contains("If this history came from another backup, keep that backup")
        )
        #expect(!RestoreText.backingUp(isFromDrive: false).contains(FullBackupStatus.quitOldMac))
        #expect(FullBackupStatus.updateOtherMacs(isRestored: true).contains("not the old one"))
        #expect(!FullBackupStatus.updateOtherMacs(isRestored: false).contains("old one"))
        for isFromDrive in [false, true] {
            let said = RestoreText.backUpToo(isFromDrive: isFromDrive)
            #expect(said.contains("off on this Mac") && said.contains("you get a new code to save"))
            #expect(said.contains("take up room there twice") == isFromDrive)
        }
    }
}

@Suite struct SavedCodeCheckTests {
    private func check(_ typed: String, _ code: RecoveryCode) -> SavedCodeCheck {
        SavedCodeCheck(typed, for: code)
    }

    @Test func theEndOrTheWholeCodeMatchesAndNothingElse() {
        let code = RecoveryCode(secret: Data(0..<16))
        let end = String(code.text.suffix(4))
        #expect(check(end, code) == .right)
        #expect(check(" \(end.lowercased()) ", code) == .right)
        #expect(check(code.text, code) == .right)
        #expect(check(code.text.replacingOccurrences(of: "-", with: ""), code) == .right)
        #expect(check("", code) == .incomplete)
        #expect(check(String(end.prefix(3)), code) == .incomplete)
        for length in [4, 9, 20] {
            #expect(check(String(code.text.prefix(length)), code) == .incomplete)
        }
        let other = end.last == "2" ? "3" : "2"
        #expect(check(String(end.dropLast()) + other, code) == .wrong)
        #expect(check(String(code.text.dropLast()) + other, code) == .wrong)
    }

    @Test func lettersThatLookLikeDigitsCount() {
        for _ in 0..<200 {
            let code = RecoveryCode()
            let end = String(code.text.suffix(4))
            let spoken = end.replacingOccurrences(of: "0", with: "O")
                .replacingOccurrences(of: "1", with: "l")
            #expect(check(spoken, code) == .right)
        }
    }
}
