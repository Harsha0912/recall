# End the older Google Drive archive, and delete nothing until the person chooses

"Keep old video and audio on Google Drive" moved old recordings off the Mac once they were on Drive. It can't be turned on any more, and Recall doesn't send anything through it. A data folder from an earlier build can still hold its file, `google-drive-on`.

Recall doesn't ignore that file and doesn't remove it by itself. Both would let the next cleanup delete old recordings that never reached Drive, because the person was told that they stay until a copy is safe. So while the file is there:

- No recordings and no text are deleted by age or space (`RetentionJob.runUnlessHeld`). Text is held too, so that everything waits for one choice.
- Database copies from before an upgrade stay too, because one can hold the only text of an earlier history. Files that no recording points at are still cleaned up, except those of an earlier history.
- Nothing is uploaded. Copies of recordings the person deletes are still removed from Drive.
- In a build that can sign in, recordings that are only on Drive still play.
- Settings says that the archive has ended and that the limits don't apply until it is turned off. The menu says **Storage Limits Are Off…** when nothing else needs attention. `recall status` says that nothing is deleted, and why.

The cost is that text stays longer than the limit and the disk can fill up. That is visible and can be undone. A deleted recording can't.

Turning it off says what goes next, with Cancel first: the limits apply again at the next cleanup, also to recordings without a copy, and Recall can't play what is only on Drive any more. The copies stay or go, as the person chooses. If the choice is interrupted, for example while copies are being deleted, the file is still there and everything on this Mac stays held. Copies that were already deleted are gone. If Recall can't remove copies of deleted recordings, for example in a build that can't sign in, it asks once more and can then be turned off anyway.

The dialog says to raise the limits first to keep more. The app normally reads them only when it starts, so turning off reads `config.json` again. It stops if the file is broken, or if it is gone while Recall still uses other limits than the defaults. If the setting is turned off while the database is still opening, the start reads the limits again too. After a held cleanup, Recall also forgets how much it used at the last one, so that weeks of held recordings don't count as new when the disk is short of space.

If the copies stay on Drive, Recall can't delete them later. So turning off first writes the date to `google-drive-kept`, and only then removes the setting. If that date can't be written, the setting stays on. From then on, Delete Recent and `recall delete` say that copies may still be on Drive and how to delete them, when they remove a recording from before that date. A cleanup by age or space, `recall status`, Settings and the uninstall script say it too. The Timeline has no delete of its own. No date is written when the dialog deleted the copies. Recall can't know about copies that a build from before this one left there, or see when someone deletes them in the browser, so it says "may".

The file is read at the start of every cleanup, and again before each recording from an earlier history, each database copy and the storage limit. So it also counts when it appears while Recall runs, for example when someone puts an old data folder back. A cleanup that has already begun with old recordings and their text finishes those, and so does one that has begun to make room. Their copies on Drive then stay.

"Turn Off, Delete Copies" first looks for a copy of a recording this history knows. If there is none, as in another Google account or with another Google client, Recall deletes nothing, says so and asks once more. So the wrong account isn't emptied by mistake. The copies this history knows go last, so if deleting stops halfway, the next try still finds them and goes on. In the right account, the copies of another Mac go too, and the dialog says that. It needs the history to be open for that. The second question opens from the run loop, see `2026-12-12-quit-request-runs-from-the-run-loop.md`.

Recall crosses a deleted recording off only in a Google account that has a copy of some recording this history knows. In an account without any, the names wait, and turning off asks about them.

`MediaArchiver.offload` and `backUp` stay in RecallKit without a caller, because the tests for matching copies use them.

Tests: `anOldArchiveFileHoldsTheCleanupUntilItIsTurnedOff`, `anArchiveFileThatAppearsDuringACleanupHoldsTheRest`, `aHeldCleanupStartsTheDiskCountAgain`, `raisedLimitsCountWithoutReopening`, `aCleanupSaysWhenCopiesStayOnGoogleDrive` and `theOldArchiveCanNeverBeSwitchedOnByTheApp` in `RetentionJobTests.swift`, and `anArchiveFileThatAppearsKeepsTheOtherUnlistedRecordingsAndTheDatabaseCopy` in `LostHistoryCleanupTests.swift`, and `aDeleteSaysWhenCopiesStayOnGoogleDrive`, `deletingEveryCopyNeedsOneOfThisHistory` and `aRemovalWaitsWhileSignedInToAnotherAccount` in `DriveForgetListTests.swift`.
