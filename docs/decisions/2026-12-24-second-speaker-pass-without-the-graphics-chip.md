# Load the second speaker pass without the graphics chip

From macOS 15 on, the second speaker pass asks Core ML for the processor and the Neural Engine only. On macOS 14 it keeps the library's default, all chips, because the library warns of a crash there with this setting.

Recall loads these models again for every pass that runs. With all chips, Core ML prepares two of them for the graphics chip each time and copies their weights. In a trial outside Recall, on one Mac, macOS counted 19.7 MB written for each repeated load. Without the graphics chip it counted 0.0 MB after the first load. Almost none of it reached the drive in that trial, so this is about macOS's write limit, not about wear.

The results can differ slightly between chips, so a speaker name could change.

Where to look: `FluidOfflineDiarizer.modelConfiguration` in `Sources/RecallAudio/Engines`, and `SpeakerBatchTests`.
