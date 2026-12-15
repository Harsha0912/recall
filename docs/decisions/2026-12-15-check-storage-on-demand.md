# Check local storage when someone opens Storage or chooses Refresh

Settings reads file sizes in the background. It leaves the live database alone so the check does not take a database lock during capture. It counts the database, its write log and shared memory file, upgrade backups and local video and audio. It never reads recordings or asks Google Drive for sizes.

These are file lengths. Compression and shared blocks can change how much space the files occupy on disk. A large media folder takes longer to check, and files can change while the check runs. The numbers stay on screen until the next check.

Storage warns below 10 GB available on the volume holding the data folder. This gives someone time to free up space. It does not predict when recording might stop or change retention. If macOS cannot report capacity, Storage shows “Unknown” and skips the warning.

See `Sources/RecallApp/SettingsWindow.swift`, `StorageSummary.swift`, `StorageSnapshot.swift` and `Tests/RecallAppTests/StorageSnapshotTests.swift`.
