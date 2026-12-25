# Load the second speaker pass without the graphics chip

From macOS 15 on, the second speaker pass asks Core ML to leave out the graphics chip. That leaves the processor and the Neural Engine. By their formats, most of these models probably run on the processor then; one of them always does. On macOS 14 the pass keeps the library's default, because the library warns of a crash there with this setting. `recall transcribe` on a whole file keeps the default too: it loads the models only once.

Recall loads these models again for every second pass that runs. In a trial outside Recall, on one Mac with macOS 27.2.1, macOS counted 19.7 MB written for each repeated load with the default, and 0.0 MB without the graphics chip. The first load wrote 148.5 MB with the default and 34.2 MB without the graphics chip. A macOS update or a new download of the models probably brings a first load back. The trial covers loading only, not the pass itself. Almost none of the repeated writes reached the drive, so this is about macOS's write limit, not about wear.

What it can cost:

- Results can differ slightly between chips, so a speaker name could change.
- Work that ran on the graphics chip moves to the processor or the Neural Engine. A pass can take a different time, and use the processor and memory differently.
- If a pass takes longer than the 5 seconds Recall waits at quit, the last stretch keeps its live names. The words are already saved.

Tests check which setting the pass asks for. They don't load the models, so they can't show that the library follows it.

Where to look: `FluidOfflineDiarizer.modelConfiguration(wholeFile:)` in `Sources/RecallAudio/Engines`, and `SpeakerBatchTests`.
