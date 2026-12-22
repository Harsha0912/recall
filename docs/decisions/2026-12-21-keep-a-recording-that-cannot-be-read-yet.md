# Keep a recording that cannot be read yet

This changes one rule in `DECISIONS.md`, under "2026-12-05: Media whose row stayed busy is added later": a recording whose row cannot be read no longer counts as lost.

A recording whose save was put off waits on disk with an encrypted note, and the media sweep adds it to the database later. Before this change, any failure to read the note or the recording counted as a loss. The sweep deleted the note and then, once the recording was 15 minutes old, the recording. A brief read error could delete a good recording.

`PendingMediaRows.recover` now gives up only with proof:

- The recording is missing.
- The note opened, and the recording has the wrong size, is not a Recall file or fails its integrity check.
- The note did not open, and the recording is not a Recall file or ends where the format shows it was cut off. A failed integrity check is not enough here, because it could also mean the wrong key.

Anything else keeps both files for the next sweep and counts as unread, not lost. That covers a file that cannot be opened, a read error, a key that is unavailable or wrong, a file from a newer version, a damaged note beside an intact recording, and a damaged note beside a recording that fails its integrity check. The retention report says how many it kept.

`MediaSweep` checks the disk directly for a note or a recording before it treats the other as loose, because a folder listing can come back incomplete. It also reads the database's file list after it lists the folder. If another process recovers a recording in between, the sweep sees its row.

The cost is disk space in rare cases. A recording that never becomes readable, or whose note is damaged, can stay until a delete covers the time it was written. Retention by age does not reach it, because it has no row.

`RecoveryReadErrorTests.swift` covers audio and video.
