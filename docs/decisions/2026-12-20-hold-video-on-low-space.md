# Stop screen video before the recording disk fills

Retention runs periodically and protects recent material. A large new movie can arrive between runs. The video writer needs its own check, even when every saved movie is still within the chosen retention period.

`FrameRecorder+Space` checks the recording volume at startup and every five seconds while capturing or waiting for space. Below 5 GB free, or when the reading fails, the recorder stops accepting frames and closes the source. It waits for a confirmed 6 GB to avoid repeatedly starting and stopping near the boundary. It checks eligibility again after the source starts, before consuming any frames. Pause, opt-out, sleep, lock, a changed trial and discarded buffers take precedence over recovery. The hold belongs to this recorder instance. A new process measures space again at startup.

`FrameRecorder+Frames` runs `VideoSpace.checkWrite` separately for each finished movie on the serial save queue, including early saves and local-only video. It can finish an accepted movie below 5 GB if there is room for the encrypted bytes, 16 MiB of allowance for metadata and filesystem work, and a 1 GB reserve. `EncryptedFileStore` counts the header and every sealed chunk. The allowance is an estimate. Other processes, text and audio can still consume space between the check and the write.

If space is unknown or the movie cannot fit safely, the recorder releases the buffer without creating a movie, frame rows or coverage for it. Keeping buffers indefinitely would move the pressure into memory. The visual record status reports the latest gap and a count of unsaved buffered frames for the session. Existing history and the user's retention policy stay in place. The guard does not stop other recorders, alter saved controls or clean up the disk.

`VideoSpaceTests.swift` injects capacity readings and source delays. It exercises startup, a running source with no new frames, two displays sharing a disk, the final encrypted size, local-only isolation, a pause during finalization and changes to permission during recovery.
