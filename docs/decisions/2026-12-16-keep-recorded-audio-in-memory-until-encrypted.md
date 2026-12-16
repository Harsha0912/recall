# Keep recorded audio in memory until encryption

This replaces “The plain m4a lives for a moment in a 0700 temp folder” in [DECISIONS.md](../../DECISIONS.md). That folder could be on a different volume from the encrypted recording. A crash could leave a readable clip there. Delayed transcription made another temporary copy.

`Sources/RecallAudio/AACFile.swift` gives AudioToolbox a memory buffer it can seek in while it finishes the M4A header. Recall reserves space for the actual duration of the clip. It closes the encoder and container before `AudioSegmentSaver` passes the bytes to `EncryptedFileStore`. The format stays mono AAC at 16 kHz and 24 kbps. `StoredAudio.swift` reads earlier encrypted clips into memory for delayed transcription. Startup still removes leftovers from older releases.

The cost is a buffer per active conversion. A standard 30-second clip has 480,000 samples and about 90 KB of encoded audio. The conversion rejects more than 1,048,576 samples or 16 MiB of file data. The latter leaves room for 30 seconds of uncompressed stereo at 48 kHz with 32-bit samples. The recorder reports a save failure if a write fails. A clip that cannot be read remains pending. Explicit exports and video playback use separate paths.

`Tests/RecallAudioTests/AudioRecorderTests.swift` checks that recording and delayed reads create neither temporary folder. `AudioFormatTests.swift` checks an older M4A, the last partial packet and invalid input. `AudioGateDiagnosticsTests.swift` blocks the encrypted destination and checks that no row or save time appears.
