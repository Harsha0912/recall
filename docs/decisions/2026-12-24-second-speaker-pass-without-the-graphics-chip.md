# Load the second speaker pass without the graphics chip

From macOS 15 on, the second speaker pass lets Core ML use the processor and the Neural Engine, but not the graphics chip. Core ML decides where each model runs, and parts that can't use the Neural Engine run on the processor. On macOS 14 the pass keeps the library's default, because the library warns of a crash there with this setting.

Recall loads these models again for every pass that runs. In a trial outside Recall, on one Mac, macOS counted 19.7 MB written for each repeated load with the default. Without the graphics chip the first load wrote 34.2 MB and later loads 0.0 MB. The trial covers loading only, not the pass itself. Almost none of the repeated writes reached the drive, so this is about macOS's write limit, not about wear.

What it can cost:

- Results can differ slightly between chips, so a speaker name could change.
- Work that ran on the graphics chip moves to the processor or the Neural Engine, so a pass can take a different time and use the processor differently.

Where to look: `FluidOfflineDiarizer.modelConfiguration` in `Sources/RecallAudio/Engines`, and `SpeakerBatchTests`.
