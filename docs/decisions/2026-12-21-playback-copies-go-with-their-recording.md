# Playback copies go with their recording

This follows `2026-12-18-playback-copies-belong-to-the-process-that-made-them.md`. The local server keeps the last decrypted clip for up to 30 idle seconds, so that stepping through frames does not decrypt the same clip each time. That stays.

Each kept copy now also watches the encrypted file it came from. When that file is deleted, the server removes the copy at once, even if a frame is being read from it. It does not matter who deletes the file: the app, `recall delete`, cleanup by age or another process.

- The watch starts before decryption, and checks once more that the file still exists after it is set up. A file deleted at any point of a request leaves no copy.
- Stopping `recall server run` or `recall ui --serve` with Control-C still waits for every copy, including one whose recording was just deleted.
- If a file cannot be watched, its copy is not kept. It is removed as soon as nobody reads it.
- Deleting a time range also removes copies left by processes that have ended. If it finds one it cannot remove, the delete reports it.

We did not have the deleting process remove copies that belong to a running process. The temporary folder can differ between processes, and a frame from another recording may be open.

## What it costs

- One open file descriptor for each decrypted clip, for as long as its copy exists.
- A frame request that is under way when its recording is deleted, or moved to Google Drive, can fail.
- On a data folder that does not report changes, such as some network drives, the copy goes after 30 idle seconds as before.
- The copy is removed just after the delete, not as part of it.

Nothing changes in the database, saved files or settings.

Code: `Sources/RecallScreen/RemovalWatch.swift`, `Sources/RecallScreen/DecryptedSegmentCache.swift`, `Sources/RecallKit/RecentDeleter.swift`. Tests: `Tests/RecallScreenTests/SegmentCopyLifetimeTests.swift`, `Tests/RecallServerTests/FrameCopyLifetimeTests.swift` and `Tests/RecallKitTests/RecentDeleterTests.swift`.
