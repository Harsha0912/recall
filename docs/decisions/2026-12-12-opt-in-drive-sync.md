# Keep Google Drive sync and local space saving separate

Connecting Drive gives Recall permission to copy encrypted recordings. Removing a local copy requires a second choice because playback then depends on Drive access and free disk space.

Recall requests only [the app data scope](https://developers.google.com/workspace/drive/api/guides/appdata). The app stores the refresh token in the local Keychain. Drive sees file sizes and relative media paths. The database and encryption keys stay local.

Before opening the browser for sign-in, Recall stops capture, finishes open audio and video, and keeps clips waiting for transcription. An interrupted sign-in leaves capture paused until the user resumes it. Choosing Pause explicitly still discards buffered media.

While connected, Recall suspends automatic media deletion so a failed upload cannot cost the user the only copy. Text and database backups still expire. With space saving enabled, Recall checks the downloaded bytes and verifies decryption before removing a local file. It saves a local receipt to verify the file on restore. Losing the data folder or keys can make the Drive copies unusable.

Explicit history deletion queues remote removal for the connected account. Disconnect restores missing files and leaves other Drive copies in place. Local media cleanup waits for the user to resume it so the next retention run cannot immediately delete the restored recordings.
