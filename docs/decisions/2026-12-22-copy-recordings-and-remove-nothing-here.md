# Copy recordings and remove nothing here

The full backup only copies. Turning it on removes nothing on this Mac and doesn't change when Recall deletes something. The time limits, the storage limit and Delete Recent work as they do without Google Drive. After a restore, the storage limit leaves out what is from before it, see the last section.

The older setting, "Keep old video and audio on Google Drive", works the other way round: it takes old recordings off the Mac once they are on Drive. The full backup never turns it on, and Recall no longer offers it. Someone who already has it on can still turn it off.

## One run

`FullBackup.copyRecordings` does nothing until the database has been backed up once in its own line. A moved data folder starts a new line, so it waits for a backup there, and "backed up through" is empty until the recordings are there too. Only one run, removal or turning off works on the recordings at a time.

1. It checks the Google account and lists this history's folder, `recordings/<keys>/<line>/`.
2. It removes the copies whose entry is no longer in the database. It doesn't matter why the entry went: a person, a time limit or a pause. Nothing has to be written down at the moment of the delete, so a crash can't lose it.
3. It uploads finished recordings that aren't there, the newest first. A copy with another size or checksum is replaced. A file on this Mac that is shorter than its entry says is damaged, so it never replaces a copy. A recording whose end lies more than 5 minutes ahead was made while the clock was wrong. It is sent too.
4. If Drive holds a name twice, it keeps the newest once that one matches the file here. Two entries with the same ID in Google's list are one copy, not two: the list comes in pages, and a file could be on two of them.
5. It counts what is still waiting and what can't be found anywhere. Both have to be shown, because "backed up through" says nothing about recordings that are missing.

Before removing anything, a run checks that this database made every backup in its line on Drive. If an older `recall.db` was put back and a newer backup or deletion was sent since, it didn't. The run then removes nothing and asks for a new backup, which starts a new line.

The folder belongs to one line, see the note on backing up in parts. A new, empty history has another line, so it can't empty the old one's folder.

Uploads stop while less than twice the size of the database would stay free on Drive, so recordings never take the room the next database backup needs. The reason is saved and shown, and everything stays on the Mac.

## Two Macs

Each Mac removes only its own files. A restored Mac finds its older recordings in the old Mac's folder and plays them from there. Its own runs copy them into its own folder inside Drive, without downloading them. After that the old Mac can turn its backup off without taking anything from the new one. Before that, it can: until a restored Mac has made its own copies, recordings that are only in the old Mac's folder go with it. The same happens to recordings that the old Mac deletes meanwhile, also by its time and storage limits. The restored Mac still lists them, but can't play them. So the app says to let the old Mac finish sending, then turn off Open at Login and quit Recall there, and "Back Up This Mac" is the main button after a restore from Drive. The app never says that Recall can be opened there again: the old Mac can hold recordings that never reached Drive, and its limits can delete those at the next start.

The old Mac's backup stays until a person chooses to remove it. Recall does it only while every file of this Mac's own last backup is in the Drive list, and first copies what only the older folder holds. If that Mac made another backup, or its folder has newer recordings that this Mac doesn't know, Recall asks first. Some of those can be recordings that were deleted here.

A yes covers only what the question was about. The question carries the IDs of those backups, and the name and Drive's ID of each recording (`OlderBackupExtras`). After the yes, Recall lists Drive again before it removes anything. If there is a backup, a recording or a new copy the question didn't include, it removes nothing and asks again. So a question that stays open for days can't cover what the old Mac sent since.

Removing the recordings can take long, so Recall looks once more before the last step. If something came in meanwhile, the old Mac's text and database stay and Recall asks again. By then the recordings it listed at the start are gone from the older backup, and the question says how many. It names recordings that this history has too apart from those it doesn't have. If Recall quits or fails halfway, what is left stays on Drive and the button stays too.

A backup without a list of its parts is an upload the old Mac hasn't finished, or what a removal that stopped halfway left. Recall can't tell which, so the question names it too. If that backup is complete by the time of the yes, it counts as new and Recall asks again. The backup this history came from never needs that question, also when it is half removed.

Recall forgets the older backup only after Drive lists none of its text, database or key files any more. Until then "Remove the Older Backup…" stays. This last look doesn't cover recordings. What the old Mac sends in the last seconds can stay on Drive, and Recall doesn't offer to remove it. Forgetting earlier would leave parts and a key file behind with no button for them, and together with the old recovery code someone could still put them together outside Recall. Leaving the parts of an unfinished upload alone was tried first and dropped for that reason. So a yes during an upload does cut that upload off. The old Mac notices when it checks it, doesn't count that backup and makes another. If something new comes in while the last files go, Recall says that the older backup is gone and asks about the new one. If Drive's list still shows a deleted file, Recall says that the removal isn't done, and the next try finishes it.

Copying inside Drive is one request without a download. If Google refuses it, Recall downloads the recording to a private folder, sends it again and removes the download.

## Turning it off

Recordings that are on Drive and not on this Mac can't be played any more after that, so Recall counts them first and stops until the person agrees. This also counts a recording whose file here is cut short. The count needs Google Drive, so without a connection the backup stays on and says so. It then removes this line's folder, the backup, and lists the folder once more for an upload that arrived late. If the data folder was moved to this Mac and no backup ran here yet, the other Mac may still use the recordings. They stay, and the app is told how many.

## Limits

- A recording that is deleted here stays on Drive until the next run gets through. One that is deleted on a new Mac stays in the old Mac's folder until that backup is removed. A restore doesn't bring it back, because its entry is gone.
- When the storage limit removes text or a recording, the entry can come back from a backup made before that. The next daily backup leaves it out.
- If an older database is copied over the open file and nothing newer was backed up, the recordings made in between leave Drive, because no history names them any more.
- A recording whose file is damaged but has the right length can replace its copy on Drive.
- A copy on Drive that is smaller than the recording's entry says doesn't count as this Mac's own when Recall copies recordings or removes the older backup. Earlier versions could send a file that had been cut off a moment before. Now Recall measures the file again right before sending and doesn't start if it shrank. If it shrinks after that, Recall doesn't count what it sent and tries to delete it. If that fails, the short copy stays until a later round replaces it or the recording is deleted. A round replaces a copy that is too small with the file here or with another Mac's whole copy. Removing the older backup first takes its whole copy, unless the file here has its full length: then a later round sends that one, and until then it can be the only whole copy. If no copy is whole, this Mac's own stays as it is, even if the older backup's was longer and goes with it, and Recall counts the recording as missing. A Mac without its own copy then takes another Mac's copy that is too small, and counts it as missing from the next round on. A video without frames that isn't on this Mac is never counted. With an entry of size 0, which is very rare, Recall can't tell that a copy is too small, and a file here that was cut off can replace a whole copy on Drive.
- Recall looks only at the newest copy with the same name in a folder. If a folder holds a whole copy and a newer one that is too small, it doesn't see the whole one. Removing that folder's backup then deletes both, even if that was the last whole copy. In this Mac's own folder, both go when another Mac's copy replaces the one that is too small, or when the file here does. Playing and the count after a restore still take a copy of any size except an empty one, and the count before turning off takes that too.
- When a file from the last 7 days is cut short, for example after a power cut, a Mac without this backup drops its entry too. Once a first backup has started, or on a restored Mac, Recall removes only the damaged file and keeps the entry, because Drive may hold a good copy. The recording then plays from there. `recall status` counts it as lost either way.
- If that recording was never copied, its entry stays without a file until a cleanup or a delete removes it. While the backup is on, Settings counts it as one that won't play after a restore, except a video without frames.
- While the backup is on, or on a restored Mac, and an entry has no file here, old text isn't deleted for room past that moment, except for a video without frames. A recording that Drive has gets its file back when it is played.
- A Mac that turned the backup off and left the copy on Drive drops the entry of such a recording. So does one with only the older Google Drive archive. The copy stays on Drive, but Recall can't play it any more.
- A video gets its entry when its file closes, up to 5 minutes after it began. If the database was copied in between, a restore of that backup has the text of those minutes and not the video.
- The app sends up to 100 recordings per run, so that the number in Settings keeps moving.
- A first upload can take hours, and Recall never restarts for an update while recordings are being sent. So while an update is ready, the app leaves up to 2 minutes between two runs. The gap never gets longer, so an update that can't install doesn't stop the backup. An update still waits for the run that is going. If those runs are long and the Mac locks soon after its last use, an automatic update can keep missing the gap until the upload is done or Recall quits.
- Recordings are gone from Drive once this Mac's limits delete them here. This is a backup, not extra storage.
- While both Macs' folders exist, Drive holds the older recordings twice.

Code: `FullBackup+Recordings.swift`, `StoredRecordings.swift` and `RecordingName.swift` in `Sources/RecallKit`. Tests: `FullBackupRecordingsTests.swift`.

## Nothing is sent while a delete isn't finished

Between the click on Delete and its result, no backup and no upload of recordings starts, also while Recall asks whether to try again. Recall looks again after the first checks. An upload that is already running goes on until the delete is saved. What should go is still there then. Deletions are still sent, also while the result is open.

## Making room leaves alone what is only in the backup, with one exception

On a restored Mac, many recordings are only on Google Drive. The storage limit picks only video and audio that is on this Mac. But deleting old text for room (`storage.deleteOldTextWhenFull`) deletes everything from that time, also the entries of recordings without a file here, and the backup then removes its copies. That frees no space on this Mac. So with a backup or after a restore, that cleanup stops at the first recording that has no file here (`StorageBudget.firstOnlyInBackup`), and says so. Browser video that Recall saved without an address doesn't count there, because it is never in the backup. Neither do recordings that the time limits remove in the same cleanup, so a dry run and the question below name the text that really goes. One exception stays: when text goes, later videos of Recall's own windows can go with it, also ones that are only in the backup.

Playing such a recording puts its file on this Mac. Without another rule, the storage limit would pick it first, because it is old, and the backup would then remove its copy too. So on a restored Mac, that cleanup never picks a recording from before the restore, whether its file is here or not, and old text goes only up to the first of them. This stays so after the older backup is gone, because this Mac's own copy on Google Drive is then the only one. Those files don't count toward the limit either. If they did, playing old recordings would push out newer ones. The cost is that they come on top of the limit. Recall takes the time of the restore from `full-backup-source.json`. If that file can't be read, every recording is kept. This goes by dates. If a clock was wrong, also during the restore itself, a recording from before the restore can carry a later date. It then counts as a new one. Deleting by hand works as before, here and on Google Drive.

Without a number in `config.json`, a small Mac keeps video for 7 days and a strong one for 14. A backup doesn't say which one made it. So a restored history without its own number keeps video for 14 days on every Mac, for good. A number the person set counts as it is.

The time limits still apply to those recordings, as on the old Mac. A restore removes `cleanup-dates.json`, so Recall compares the date with the newest restored recording. If that is long ago, it asks first. The question says that the history was restored, counts recordings that are only in the backup, and says that deleting those is final.
