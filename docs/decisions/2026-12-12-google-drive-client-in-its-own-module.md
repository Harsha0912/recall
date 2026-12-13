# Talk to Google Drive with a small client of our own, in its own module

The Drive archive (old video and audio, opt-in, off by default) needs three calls: upload a file, list files, delete a file. Google's Swift libraries pull in GTMSessionFetcher and more packages; three REST calls over `URLSession` are about 150 lines. The client lives in a new `RecallDrive` module that depends on nothing else in Recall, so the network code cannot reach the database or the Keychain, and a beginner can read it in one file.

Choices in it:

- **The hidden app folder.** Files go to `appDataFolder` with the `drive.appdata` scope. Recall can see only its own files, the user's other Drive files are out of reach, and Google lists the scope as non-sensitive, so the app needs no security review.
- **Resumable uploads.** A five-minute video segment can be tens of MB, and Google suggests simple uploads only up to 5 MB. A resumable upload is two requests: one to open a session, one PUT with the file streamed from disk.
- **Check every upload.** An upload counts only when Drive reports the same size and MD5 as the file on the Mac. On a mismatch the client deletes the Drive copy and throws, so the caller keeps the local file. The archive step must delete a local file only after a checked upload.
- **Clear errors.** 401 becomes "sign in again" and a 403 with `storageQuotaExceeded` becomes "your Google Drive is full", so the menu can say what to do. Deleting a file that is already gone succeeds, so a retry after a crash does no harm.

The files Recall uploads are its media files as they are on disk, already encrypted with AES-GCM and the "Recall media key" from the Keychain, so Google never receives plain video or audio.

Tests: `Tests/RecallDriveTests/DriveClientTests.swift`, with a fake transport. Nothing here has talked to the real Drive yet; that needs the Google sign-in PR and an OAuth client ID.
