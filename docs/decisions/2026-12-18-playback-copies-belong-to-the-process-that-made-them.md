# Playback copies belong to the process that made them

To show a frame from a saved clip, Recall decrypts the clip to a private file in the system temporary folder, under `recall-playback/<data folder id>/`. Every Recall process that reads the same data folder shares that location: the app's local server, `recall server` and `recall frame`. Each process deletes its own copies when it is done. The frame cache deletes its last copy after 30 idle seconds or when the server stops.

## The problem

A process that ended without that cleanup left its copy behind. That happens after a crash, a forced quit, a closed terminal, or a stop during an update. The only cleanup was the media sweep at app start and after retention. It removes only copies older than 15 minutes, because a younger copy might belong to another process that is still playing. A decrypted screen clip could stay in the temporary folder until a sweep at least 15 minutes later. The command-line tools never swept.

## What we chose

- Each copy's name starts with the ID of the process that made it: `<pid>_<random>.<extension>`.
- Before it writes a new copy, and in every media sweep, Recall removes the copies whose process no longer exists. The check is signal 0, and only "no such process" counts as ended.
- A copy whose process still runs is never removed early. The 15-minute rule still applies to it, and to any name without a process ID, such as copies from older builds.

## Why this is safe while other apps play

- A running process's copies are removed only by that process or by the existing 15-minute rule.
- If macOS reuses an ended process's ID, its copy looks owned and waits for the 15-minute rule. The mistake can only keep a file longer. It never removes a file in use.
- A permission error counts as a running process.

## What it costs

- One listing of a small folder for each new playback copy.
- The empty `recall-playback/<id>` folder for each data folder stays, as before. Removing it could race with another process about to write into it.

## Where to look

- `Sources/RecallStorage/EncryptedFileStore+Reading.swift`: `decryptToTemporaryFile`, `removeAbandonedPlayback`, `isAbandonedPlayback`.
- `Sources/RecallStorage/MediaSweep.swift`: the playback part of `run`.
- Tests: `playbackRemovesCopiesOfEndedProcessesAndKeepsThoseStillPlaying` and `sweepRemovesPlaybackCopiesOfEndedProcessesAndKeepsRunningOnes`.

Early cleanup accepts only regular files owned by the current user with one hard link and a playback name containing a process ID, a UUID and a file extension. It leaves folders, links and other names alone. The regular age-based sweep still runs separately.
