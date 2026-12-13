# Name each Drive copy by its media path, with no table of uploads

`MediaArchiver` uploads the video and audio files a retention run is about to delete. Each copy on Drive is named with the file's path in the data folder, such as `media/video/2026-12-01/<uuid>.mov.enc`. Before uploading, the archiver lists Recall's Drive folder once and skips every file whose name is already there.

Why no table: Drive's app folder is the record. A schema change would mean an upgrade with a full database backup for one list of names, and a table could disagree with Drive after a crash or a delete in Drive's settings. A name on Drive can be trusted because `DriveClient` deletes any copy whose size or MD5 does not match, and an unfinished resumable upload never becomes a file. Media paths hold a fresh UUID, so names never collide.

Stops early: when Drive says to sign in again or that it is full, the archiver stops, since every later upload would fail the same way. Other errors are noted per file and the rest go on.

What it does not decide: what the retention run does with a file that failed to upload. That is for the PR that wires the archiver in, together with the setting that turns it on.

Code: `Sources/RecallKit/MediaArchiver.swift`. Tests: `Tests/RecallKitTests/MediaArchiverTests.swift`.
