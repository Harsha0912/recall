# Save recordings on drives without safe renames

Recall writes each recording to a temporary file, then moves it to its final name with a rename that fails if the name is taken. exFAT drives do not support that rename. Every sound and video save failed there, and Recall removed the finished file. The local server could not start either, because it created its token with a hard link, which exFAT also lacks.

`NewFile.place` still tries the safe rename first, so nothing changes on ordinary Mac drives. If the drive says it is not supported, Recall flushes the finished file to the drive, then tries a hard link. If links are not supported either, it takes a lock, checks that the name is free and renames the file into place. An existing file, folder or link is never replaced, and the contents are on the drive before the final name is.

exFAT keeps no journal. A power cut during the rename itself could still lose the new name, but should not leave a half-written recording under it.

The lock is `recall-new-file.lock` in the data folder. Only Recall uses it, and a save gives up after 30 seconds instead of waiting forever. Another program that creates the same name between the check and the rename would lose its file. Recording names are random, so this is very unlikely.

`ServerToken` uses the same helper. On such a drive, replacing a token takes the same lock, so a new token cannot be overwritten by another process that is creating the first one.

macOS keeps some file details in hidden `._` companion files on exFAT. `PendingMediaRows.isSidecar` ignores them, so a companion is not mistaken for the note about an unsaved recording.

`NewFileTests` covers the fallback on any drive. `ExternalDriveAudioTests` and `ExternalDriveTests` run only when `RECALL_TEST_EXFAT` names a folder on an exFAT disk.
