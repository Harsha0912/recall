# Send the full backup to Google Drive

`FullBackup` sends the encrypted database, the settings and the locked keys to the hidden Recall folder in Google Drive. `FullRestore` brings them back with only that Google account and the recovery code. The app calls them only after someone turns the backup on or starts a restore.

## When something is sent

Turning the backup on asks Google which account this is and saves the locked keys on this Mac. It sends no file. The first upload happens when `run` is called. `full-backup.json` in the data folder says whether it is on, which account it uses, when it last finished and what went wrong. It holds no code and no readable key. What went wrong is saved as one of Recall's own sentences, because an error from the system can hold the address of an open upload or a path on this Mac.

A backup is due once a day. It is also due as soon as something was deleted that the last finished backup still holds, or when `config.json` differs from the one in that backup. A restore would otherwise undo a shorter time limit or a newly hidden app. Sound that a pause dropped doesn't make a backup due, because its record is enough.

After a failure it waits an hour, then 2, 4, 8 and 16, and at most 24. Each try copies and cleans the whole database, so a backup that keeps failing must not do that every hour. A backup that stopped for a deletion or was cancelled doesn't make the wait longer. `run` doesn't look at the wait, so Back Up Now always starts. `tryAgainSoon` clears it after a new sign-in. `sendDeletions` never waits. `isStale` is true after 3 days without a finished backup.

## The right Google account

Two accounts can hold files with the same names, so a name proves nothing.

- Turning on saves Google's own ID for the account. Google allows this request with the hidden folder permission Recall already asks for.
- Every listing first checks the ID again. A different account stops the work before anything is read, sent, removed or marked as done.
- The sign-in is pinned for the whole job. If someone signs out or signs in again, the next request fails instead of going to the other account.

Waiting deletions stay on this Mac until the right account is back.

A restored history remembers which account and which backup it came from. Turning the backup on with any other account is refused, because later deletions would never reach the backup it came from. The person can sign in to the first account, or choose to leave that backup behind. If they leave it, it stays there and can still be restored with its code, with everything deleted since.

## Files on Drive

- Every upload and download is compared by size and MD5. The backup's own SHA-256 checks still run after that.
- Drive allows two files with one name. A replacement is uploaded before the old file is removed. If that stops halfway, the newest file counts, and the next change to that name removes the others.
- A passing fault is tried again up to four times, after 2, 10, 30 and 60 seconds. When someone turns the backup on or off or starts a restore, the first check of the account is tried once, so that a person who is waiting gets an answer. After that check, these retry too. This covers a dropped connection, a busy server and an upload whose answer was lost. Google answers 403 both when it is asked too often and when access is refused, so a refusal is only reported after the last try. A full Drive or an ended sign-in is not retried.
- After the last try, later requests in the same job are tried once until one gets through, so a lost connection is not waited for at every file.
- If an upload stops for longer than that, the next backup starts from the beginning and removes the unfinished one. An upload that never gets through in one go never finishes. Continuing where it stopped can come later.
- The database goes under `backup/` and the recordings under `recordings/`, see `2026-12-22-copy-recordings-and-remove-nothing-here.md`. The older setting that keeps old video and audio on Drive uses other names, and each leaves the other alone.

## Room on Drive

The old backup stays until the new one is checked, so for a while both are there. Recall removes its own unfinished upload first, and then does not copy anything unless the whole database fits in the free space. It checks again once it knows the exact size. If Drive fills up during an upload, it removes the parts it had sent right away. After a first backup, the locked key file stays. After a backup it notes when less than twice that is left, so the app can warn before a backup fails. If Google does not answer that last question, the backup still counts and the earlier warning stays as it was.

## When this Mac lost its history

If `recall.db` is lost, Recall starts a new history, but the backup is still on. The new database doesn't know the old backup, so deletions no longer reach it. Every backup looks for finished backups with the same keys that this history neither made nor came from. Their IDs go into `olderBackups` in `full-backup.json` before anything is sent, and stay until those backups are gone. Another Mac's current backup counts too. The app has to say that an older backup exists and still holds what was deleted since. Recall never removes it by itself. Another Mac with the same keys can also have made such a backup, and Recall can't tell the two apart.

## Turning it off

A running upload is cancelled within about a second, also in the middle of a file. This Mac's copies of recordings are then removed. Recall waits up to 30 seconds for a running backup to stop and removes the backup, and the tables last. If the Mac is offline, or the running backup is busy on this Mac for longer than that, "turning off" is saved, nothing more is sent, and the removal has to be tried again. It needs the same Google account. If the backup is not on Drive, for example because access was removed in the Google account, Recall says so and the person can turn it off anyway. If the account is closed or lost, `turnOffWithoutRemoving` turns the backup off on this Mac without contacting Google. The app has to offer it separately and say that the copy on Drive stays, encrypted, and can still be restored with the code.

Every time the backup is turned on it gets a new ID. A backup that started before it was turned off and on again stops, so it cannot send keys locked with the old code.

## Restoring

A restore brings back the database. Recordings stay on Drive and are fetched when someone plays them. After that they are on this Mac too, and the storage limit leaves them alone. The older setting that keeps old video and audio on Drive stays off.

Restoring does not turn the backup on for the new Mac. The person has to choose that.

## What the app does

- It tries again to turn off while "turning off" is saved. If the person chose to leave the copy, it finishes that instead.
- It uses a sign-in that is pinned with `pinnedToken`.
- "Turn Off, Delete Copies" for recordings leaves this backup alone.
- After a restore it asks whether this Mac should back up too. Until it does, deletions wait, and the older backup still holds what was deleted.

Removing Recall's access in the Google account can delete the hidden folder. Recall can't prevent that.

## What Google can see

The database, settings, keys and recordings are encrypted before they leave the Mac. Google still sees how many files there are, their sizes and when they were sent. Names show whether a file is video, audio or part of a backup, the day a recording was made, random IDs and a fingerprint of the key. The fingerprint shows which files belong together and can't open anything.

Google can also see that something was deleted, about when, and how many deletion records there are. Each has a number and a size, but what it says is encrypted. When a recording is deleted here, its file goes from Drive too, so Google sees which file that was. The app says this in short, both before and after the backup is turned on.

## When Google refuses the sign-in token

A token is kept until the Mac's clock says it has run out. If the clock was wrong when it came, it can look good for days after Google stops taking it. So when Google answers 401, Recall drops that token, gets a new one and asks once more. A running backup stays with the account it started in: if someone signs in to another one in between, it stops instead of asking again. Only if that fails too does it say that you have to sign in.

## Tests

A restore from the wrong Google account, or one that changes partway, leaves the Mac as it was: `aRestoreFromTheWrongAccountLeavesTheMacAsItWas`.

The tests use a fake Drive that keeps files, pages its lists, has a storage limit and holds more than one account. Every request of a backup fails once, in three ways, and the account changes at every request after the first. No real Google account was used, so real sign-in, speed and Google's own limits are untested.

Code: `DriveBackupStore.swift`, `FullBackup.swift` and `FullBackupState.swift` in `Sources/RecallKit`, and `DriveAccount.swift` in `Sources/RecallDrive`. Tests: `FullBackupTests.swift` and `FakeGoogleDrive.swift` in `Tests/RecallKitTests`.

## A copy that Recall doesn't remove any more

A backup can stay on Google Drive without Recall looking after it: when the person turns the backup off and leaves the copy there, when Recall can't find it or can't read its own settings, when a restored history goes to another account or turns its own backup off again, and when a restore replaces an earlier backup on the same Mac. In each of these cases Recall writes the date to `full-backup-left` before it forgets the backup. If the date can't be written, Recall doesn't forget the backup and tries again.

**The choice to leave the copy is saved first,** as `isLeavingCopy` next to "turning off" in `full-backup.json`. From then on every try to turn off, automatic or by button, finishes leaving it. `turnOff` itself checks this, so no caller can remove the copy by mistake. Finishing needs no Google sign-in and also runs with damaged tables. A removal that is already running stops within about a second, and what is still there then stays. Without this, a busy backup, a full disk or a quit in between left only "turning off" saved, and the next automatic try removed the copy, with recordings that were nowhere else.

A file without `isLeavingCopy` means removal, as before. Turning the backup on again starts a new file, so an old choice never holds up a later removal. If the choice can't be saved, for example on a full disk, Recall keeps to it until it quits, and says that it isn't saved. After that, a removal that had already begun can go on. Until turning off is finished, Settings says that nothing more is removed, and offers "Try Turning Off Again".

While Recall is still leaving a copy, every delete says that the copy may still hold it. Once the date is written, so does a delete that reaches back before that date. While a restored Mac is leaving its own copy, a delete that reaches back before the restore names the older backup too. Once that is finished, Recall no longer knows which backup the history came from, and the one sentence stands for both. Settings says how to delete it by hand, and the setup window says that an earlier recovery code still works. Recall can't see when someone deletes the copy in the browser, so it says "may".

A restored history also remembers when it was restored. Until its older backup is removed, a delete that reaches back before then says that the older backup can still hold it, whether the backup on this Mac is on or off. "Removal from your full backup is pending" only appears while Back Up Everything is on.

If the Google account has copies from the older setting that kept old recordings there, the restore writes `google-drive-kept`, so deletes on the new Mac mention them. The setting itself isn't restored, and the result says that.

Tests: `aDeleteOnARestoredMacPromisesOnlyWhatRecallRemoves`, `aBackupThatIsRemovedLeavesNothingToSay` and `aRestoreSaysWhenTheOlderArchiveIsOnDrive` in `FullBackupTests.swift`, `aBackupThatWasLeftBehindIsSaidOnAndOff` in `FullBackupStatusTests.swift`, and `aDeletionSaysWhenTheFullBackupStillHoldsIt` in `RecentDeleterTests.swift`.
