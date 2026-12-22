# Send the full backup to Google Drive

`FullBackup` sends the encrypted database, the settings and the locked keys to the hidden Recall folder in Google Drive. `FullRestore` brings them back with only that Google account and the recovery code. Nothing in the app or the command line calls either one yet, so nothing is sent.

## When something is sent

Turning the backup on asks Google which account this is and saves the locked keys on this Mac. It sends no file. The first upload happens when `run` is called. `full-backup.json` in the data folder says whether it is on, which account it uses, when it last finished and what went wrong. It holds no code and no readable key. What went wrong is saved as one of Recall's own sentences, because an error from the system can hold the address of an open upload or a path on this Mac.

A backup is due once a day, and again as soon as something was deleted that the last finished backup still holds. After a failure it waits an hour, so a backup that keeps failing does not send everything over and over. `isStale` is true after 3 days without a finished backup.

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
- Only names that start with `backup/` are read or changed. The recordings that Recall keeps on Drive are left alone, and that feature ignores these names.

## Room on Drive

The old backup stays until the new one is checked, so for a while both are there. Recall removes its own unfinished upload first, and then does not start unless the whole database fits in the free space. If Drive fills up during an upload, it removes the parts it had sent right away. After a first backup, the locked key file stays. After a backup it notes when less than twice that is left, so the app can warn before a backup fails. If Google does not answer that last question, the backup still counts and the earlier warning stays as it was.

## Turning it off

A running upload is cancelled within about a second, also in the middle of a file. Recall waits up to 30 seconds for that backup to stop. The backup is then removed, and the tables after it. If the Mac is offline, or the running backup is busy on this Mac for longer than that, "turning off" is saved, nothing more is sent, and the removal has to be tried again. It needs the same Google account. If the backup is not on Drive, for example because access was removed in the Google account, Recall says so and the person can turn it off anyway. If the account is closed or lost, `turnOffWithoutRemoving` turns the backup off on this Mac without contacting Google. The app has to offer it separately and say that the copy on Drive stays, encrypted, and can still be restored with the code.

Every time the backup is turned on it gets a new ID. A backup that started before it was turned off and on again stops, so it cannot send keys locked with the old code.

## Restoring

A restored history needs "keep recordings on Google Drive" to be on. Without that, the first cleanup on the new Mac would drop the entries for older video and audio whose files are only on Drive. So the switch turns on together with the database. Just before the database is moved into place, Recall writes down which file it is. The switch counts as on only when that exact file is the database, so a refused restore or a crash before the move leaves it off, and a crash after the move leaves it on.

Restoring does not turn the backup on for the new Mac. The person has to choose that.

## What the app still has to do

- Try to turn off again while "turning off" is saved.
- Give this a sign-in that is pinned with `pinnedToken`.
- "Turn Off, Delete Copies" for recordings removes every file in the hidden folder, including this backup. It has to say so or leave the backup.
- Removing Recall's access in the Google account can delete the hidden folder.
- A restored Mac that never turns the backup on keeps its deletions waiting. It has to choose between continuing and removing the backup.

## Tests

The tests use a fake Drive that keeps files, pages its lists, has a storage limit and holds more than one account. Every request of a backup fails once, in three ways, and the account changes at every request after the first. No real Google account was used, so real sign-in, speed and Google's own limits are untested.

Code: `DriveBackupStore.swift`, `FullBackup.swift` and `FullBackupState.swift` in `Sources/RecallKit`, and `DriveAccount.swift` in `Sources/RecallDrive`. Tests: `FullBackupTests.swift` and `FakeGoogleDrive.swift` in `Tests/RecallKitTests`.
