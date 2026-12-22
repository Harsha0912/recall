# Turn the full backup on from Settings

"Back Up Everything to Google Drive" sits in Settings, under Storage. It is off until someone turns it on. Until then no table, file or upload exists for it.

## Turning it on

1. Sign in to Google.
2. Save the recovery code. Recall shows it once and asks people not to share their screen meanwhile. The window also asks macOS to stay out of screen sharing, but newer capture tools can ignore that. Copying the code marks it as secret for clipboard tools, and clears it after 90 seconds or when Recall quits. A crash can leave it on the clipboard.
3. Type the code back. The backup turns on only if it matches.

Leaving at any point before that keeps everything as it was, and signs out again if the sign-in was only for this.

It also turns on the setting that keeps recordings on Google Drive, because "everything" includes video and audio. That setting can't be turned off while the full backup is on. It stays on after the full backup is turned off, and after a restore, because older recordings may exist only on Drive and the first cleanup would drop them otherwise. So new recordings keep going there, and the app says so before the person chooses.

## What the app says

- What leaves the Mac, in one sentence, both before and after turning it on.
- That something deleted while Drive is out of reach can come back if the Mac is lost before Recall can reach it again. This line shows the whole time the backup is on.
- How many recordings are not safely on Drive yet. The database and the recordings go separately, so a finished backup alone does not mean everything is there. Recall lists Drive for every count. A recording on this Mac only counts as safe when its one copy has the same size and the same saved checksum. A copy that hasn't been checked yet counts as not safe. It also counts older recordings that are not on this Mac and have no usable copy in this Google account, as after a change of account or after deleting the copies. Once nothing is waiting, a line names the time up to which everything else is there, even if some older recordings are missing. Rows without pictures are left out when they have no file and no copy: they are gaps, or browser video saved without an address, which is never sent. The count is dropped when a check fails, when someone signs in or out, and when either Drive option is turned on or off, and then Recall says it could not check.
- When the last backup of text and the database finished. After 3 days without one, the menu says backups have stopped.
- When Drive has less room than two backups need.
- When Google needs a new sign-in.

If Recall can't read its own backup settings, no backup runs and the app says so. Turning it off then leaves the encrypted copy on Drive, because Recall no longer knows which account it is in.

## Deletes

A delete is sent on its own, checked every minute, even in the hour that Recall waits after a failed backup. It waits while Drive can't be reached or the sign-in has ended, and until a running backup finishes the part it is sending.

## Restoring

A Mac with no history and no Recall keys is offered a restore in the setup window. Recall doesn't open a database until that window closes, because a restore refuses to replace a history. Recall doesn't start or retry while that window is restoring. Once the history is back, the person chooses whether this Mac should back up too. A Mac without a finished setup stays paused. If they sign in to a different Google account later, Recall asks before it leaves the first backup behind. Backup settings left on this Mac from an earlier history, even damaged ones, are removed just before the restored history is put in place, because they belong to a history that is gone. The window then says that backup is off and that a copy may still be on Drive, since Recall can no longer remove it. A Mac that lost only its Keychain keeps its history and gets the keys back. Its backup settings belong to that history, so they stay, and the window says backup is still on.

## Limits

- The Google sign-in is separate from the code. Someone with both can read everything.
- Recall can't tell whether the code was saved somewhere safe, only that it was typed back.
- A build without a Google client shows none of this.
