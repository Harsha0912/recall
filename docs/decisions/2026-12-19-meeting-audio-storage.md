# Revocation during automatic meeting saves

This replaces the storage rule in [App-scoped meeting system audio](2026-12-19-app-scoped-meeting-system-audio.md). Revocation no longer waits for encoding, encrypted file writes, database retries, or transcription handoff.

The recorder checks the original generation before preparation, before writing encrypted media, and on every database attempt. After `BEGIN IMMEDIATE` obtains the write lock, the saver checks again before and after inserting the row. The final successful check after insertion authorizes storage. Earlier denial rolls back the transaction and discards the file. Automatic saves never create recovery records, even if the database stays busy. Manual Call Mode and microphone saves keep their existing recovery path.

SQLite can finish committing after revocation. A separate check authorizes queue delivery. If it fails, the recorder skips delivery and attempts to remove only the new row and its matching file. A concurrent catch-up reader can see the row between commit and cleanup. A crash or cleanup failure can leave it available for catch-up. Revocation does not recall work already admitted to the queue.
