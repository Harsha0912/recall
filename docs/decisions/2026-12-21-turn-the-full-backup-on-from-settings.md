# Turn the full backup on from Settings

"Back Up Everything" sits in Settings, under Storage. It is off until someone sets it up. Until then no table, file or upload exists for it.

## Turning it on

1. "Connect Google Drive" opens Google's page in the browser. Settings says beside the button, in one sentence, what will be sent.
2. Recall asks Google which account this is, so an expired sign-in is noticed and opens Google's page again. One page then says "Connected to Google Drive", with the account's address if Google gives it, shows the recovery code, and asks for its last 4 characters. When they match, the first backup starts by itself.

Leaving at any point before that sends nothing, signs out again if nothing else uses the sign-in, and the button is there again. If Recall quits or crashes there, it signs out the next time it opens the history. The sign-in is in the Keychain, and Recall with another data folder can use the same one. So a small file in the data folder, `google-setup`, holds a hash of the sign-in that a setup here made, written before the sign-in is saved. Closing the setup and opening the history sign out only that one. If Recall can't tell whether something uses the sign-in, or the Keychain refuses, it stays and Recall tries again at the next start.

The code step can't go away. Google can't give the code back, and neither can Recall, so without a saved copy the backup is worthless. Asking for the end of the code shows that a copy exists and wasn't cut off. It can't show that every character was copied right, or that the copy is on another device. Typing or pasting the whole code works too and checks all of it. Asking for all 28 characters every time was safer against a slip on paper, but it needed a second page and more patience. The code is hidden while someone types, so it can't simply be read off the screen.

The page says why the code is there, and not to save it in Notes or a document on this Mac: Recall records other apps, so it could end up in its own history. Recall also asks people not to share their screen while the code is showing. The window also asks macOS to stay out of screen sharing, but newer capture tools can ignore that. Copying the code marks it as secret for clipboard tools, and clears it after 90 seconds or when Recall quits. A crash can leave it on the clipboard.

## It only copies

The backup removes nothing from this Mac, and storage limits work as without it. What leaves this Mac, by a person or by a limit, leaves Drive at the next run. It never turns on the older setting that moves old recordings to Drive ("Keep old video and audio on Google Drive"). That one isn't offered any more. Someone who already has it on still sees it, to turn it off, and turning it off keeps the Google sign-in while the full backup needs it.

Each Mac touches only its own files. Turning the backup off removes this Mac's backup with its recordings, and first ends a Google sign-in that is still open in the browser. The question before that warns about another Mac that hasn't copied its recordings yet. If recordings are on Drive and not on this Mac, Recall asks once more with their number, before it changes anything.

The backup a history was restored from stays until someone chooses "Remove the Older Backup…". It can come from an old Mac, or from this same Mac after its data folder was moved or an old database was put back, so the words fit both. If it may hold things this history doesn't have, Recall asks once more. `FullBackupStatus.oldMac` decides what Settings says about it: keep the older backup, and the old Mac if there is one, while this Mac's own backup isn't complete or can't be checked, or that the old backup can go. Only then is the button there. If the backup is off on the restored Mac, Settings says that older recordings play only as long as the old backup stays. The number it names is every recording that isn't in this Mac's own backup yet. Recall doesn't count apart which of those the older backup has, so it says that only the ones recorded on this Mac are lost with it.

## What stays in view

Settings shows the state, what isn't safe yet, "Experimental…", the buttons, and every warning that something is lost or can come back. The explanations sit behind one closed line, "How It Works": what is sent and deleted, and the steps before erasing this Mac. `FullBackupStatus.lines` is what stays in view, and `howItWorks` is what is behind the line. If Recall can't read its backup records or settings, or the backup is being turned off, there is no such line and everything shows. The line is closed whenever Settings opens. It is a button that says "Open" or "Closed" to VoiceOver.

Browser video without an address is never sent, so erasing the Mac loses it. That sentence stands in view, next to the pointer to the erasing steps, because it can't be undone.

## What the app says

- "Experimental. Keep your old Mac until you’ve checked the new one." in the setting, its setup window and the restore window. The words are in one place, `FullBackupStatus.experimental`. Setting it to `nil` takes them out everywhere in the app.
- When the backup has stopped, the first line says so, why, and when the last complete backup was: not enough room on Google Drive, not signed in, no connection, or another Google account. The menu gives the same reason. A lost connection gets into the menu only after the third failed try, about three hours. `FullBackupStatus.firstLine` decides which line comes first. If only video and audio have stopped, the line says that instead, with the reason. A stop ends by itself once Drive answers again or someone signs in: Recall then tries at once instead of waiting. Otherwise it waits longer after each failure, up to a day, so the app says that it keeps trying but not when.
- That video and audio haven't all reached Drive for 3 days, while something keeps failing or recordings still wait. Without an error it counts up to the start of the last finished round, so a Mac that was only off or asleep isn't warned about. Not while a long first upload is moving.
- What leaves the Mac, both before and after turning it on.
- When the last complete backup was, also while a newer one fails. That is the last moment for which both the database and the recordings are on Drive, `completeThrough` in `FullBackupState`. While only the database is there, the app says that there is no complete backup yet. The database counts only once Recall has listed Drive again after the upload, found every part with the right size, and read back the list of parts and the key file. After 3 days without a new one, the menu says backups have stopped. A finish date in the future, from a clock that was ahead, counts as unknown, and a new backup is due. If a time lies more than 5 minutes ahead, either the clock was wrong then or it is wrong now, and Recall can't tell which. It forgets the time as soon as it sees it, so it doesn't count once that time comes, and says that it can't tell until the next complete backup. It notes when it did that. The warnings that something is late then count from there, so they come after 3 days at the latest while this lasts. If it can't save that a finish date was ahead, it warns at once.
- That there is no backup when the last one is no longer whole. `full-backup.json` keeps the names and sizes of its files. After each round of recordings Recall looks for them, only in the account the backup belongs to. If one is missing, Recall forgets the finish date and makes a new backup. If that fails, the reason comes right after.
- "Recall keeps trying." after the reason a backup failed, only when it does. Not for another account, an ended sign-in, damaged settings, or while the backup is being turned off.
- That the backup is incomplete while a delete hasn’t reached Drive, or Recall can’t tell, and that a restore could bring it back. `full-backup.json` remembers the newest delete that was sent and why the last try failed. If Recall couldn't note a delete at all, the backup stays incomplete until the next whole one.
- That another backup is still on Drive which this history didn't make, for example after the history file was lost. Another Mac can have made it too, and may still use it, so the words don't say who did. Turning the backup off says it again.
- That something deleted while Drive is out of reach can come back if the Mac is lost before Recall can reach it again. This shows the whole time the backup is on. Until the first complete backup, the same line says that anything not on Drive yet is lost with the Mac.
- How many recordings are not safely on Drive yet. The database and the recordings go separately, so a finished backup alone does not mean everything is there. Recall lists Drive for every count. A recording on this Mac only counts as safe when its one copy has the same size and the same saved checksum. A copy that hasn't been checked yet counts as not safe. It also counts older recordings that are not on this Mac and have no usable copy in this Google account, as after a change of account or after deleting the copies. Recordings that are neither whole on this Mac nor on Drive are named right after the last complete backup, because that time says nothing about them. No time is ever named that is later than the last complete backup, because a restore can't find a recording its database doesn't know. Before the first database backup has finished no recording is sent, and the app says that they follow. Rows without pictures are left out when they have no file and no copy: they are gaps, or browser video saved without an address, which is never sent. The count is dropped when a check fails, when someone signs in or out, and when the backup is turned on or off, and until the next check Recall says that it is checking. It says it could not check only after a check failed. The count comes in before anything is sent, and each run sends at most 100 recordings, so the number moves. If the older archive setting is on, recordings that are missing may be only there, so the app says that instead of calling them deleted.
- How many sound clips on this Mac still wait for their words. A restore doesn't add those. Pausing also deletes those from the last minute, so Settings says to wait for them before erasing this Mac. If Recall can't count them, it says that instead of nothing.
- How many clips had no words when the last backup was made, until the next one. The words can be on this Mac by now, but not in that backup. A restore counts them in the restored history too.
- That up to 5 minutes of video before the last complete backup can be missing, because a video gets its entry only when its file closes. The time itself stays as it is.
- When Drive has less room than two backups need.

If the tables that keep track of the backup are damaged, no backup runs and Recall can't remove the copy on Drive. Settings says that first, and how to delete the copy in Google Drive by hand. Google's help names those steps, but nobody has tried them yet, so the words are in one place, `FullBackupStatus.deletingTheCopyYourself`. Nothing is tried again. Turning off asks its own question, which offers to leave the encrypted copy there. The damaged tables stay after that, so Settings keeps saying that a copy may still be on Drive.

If Recall can't read its own backup settings, no backup runs and the app says so. Turning it off then leaves the encrypted copy on Drive, because Recall no longer knows which account it is in.

While the backup is off, the app says that Recall isn't sending text, not that the text is only on this Mac. After a restore it also says that the older backup is still on Drive and has to stay.

## Google accounts

A restored Mac with the backup off can be signed in to another account than its history came from. Then nothing that is only on Drive plays, so Settings says so and offers to sign in. If someone turns the backup on in another account, Recall asks: sign in to another account, use this one and lose what is only in the first, or cancel. A saved code stays valid while they switch.

A second press on "Sign in to Google Drive again…" opens Google's page once more, and a sign-in that failed is said right there, without Google's own error text. If the window was closed while Google answered, nothing goes on.

What Recall decides about signing in, signing out and turning off is in `BackupDecisions.swift` in RecallKit.

## Deletes

A delete is sent on its own, checked every minute, even while Recall waits after a failed backup. It waits while Drive can't be reached or the sign-in has ended, and until a running backup finishes the part it is sending. After every delete a person makes, also one that failed halfway or was tried again, the app sends what waits right away.

## Restoring

A Mac with no history and no Recall keys is offered a restore in the setup window. Recordings or a safety copy without a database count as a history too. The offer goes away once a history is back. Recall doesn't open a database until that window closes, because a restore refuses to replace a history. Recall doesn't start while a restore is offered or running, and neither does its automatic retry every 30 seconds. Settings offers a restore only on such an empty Mac. A Mac that has its history but lost its keys is offered to unlock it instead. Once the history is back, Recall lists Drive once and says how many recordings won't play, whatever the person chooses next. It also says that only deletes that reached Drive were applied, because a missing last delete can't be noticed. Then the person is done, or chooses to back up this Mac with the same code. A Mac without a finished setup stays paused. If they connect a different Google account later, Recall asks before it leaves the first backup behind. Backup settings left on this Mac from an earlier history, even damaged ones, are removed just before the restored history is put in place, because they belong to a history that is gone. The window then says that backup is off and that a copy may still be on Drive, since Recall can no longer remove it. A Mac that lost only its Keychain keeps its history and gets the keys back. Its backup settings belong to that history, so they stay, and the window says backup is still on.

Resuming while that window is open, from the menu or with `recall resume`, does the same as its Start recording button: it closes the setup, opens a new history and records. The end of a timed pause does that too. Starting only the recorders would do nothing, because there is no database yet, and opening one behind the window would leave a restore offered that can no longer run. While the restore window is open, Resume Recording in the menu brings that window forward. A resume from outside waits until it closes. If nothing was restored, Recall then opens a new history and records, and doesn't offer the restore any more. After a restore with an unfinished setup, Recall stays paused. If someone pauses again before the start, nothing starts: the check and the change happen under one lock.

## Recall's own windows

Recall can record its own windows, but only the search window is ever let into the picture or read as text. The window with the recovery code is a different one and is never approved for a picture. A separate picture of the search window holds only that window, so the code can’t be in it. `theWindowWithTheRecoveryCodeIsNeverRecorded` holds that.

## Limits

- The Google sign-in is separate from the code. Someone with both can read everything.
- Recall can't tell whether the code was saved somewhere safe, only that its end was typed back.
- A build without a Google client shows none of this.
