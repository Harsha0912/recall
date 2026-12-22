# Save sound while the speech check model loads

On a new Mac the speech check downloads its model the first time it hears something. Until it answered, clips stayed in memory. When a connection hangs instead of failing, that could take minutes, and quitting or a crash lost the sound.

The check now waits at most 5 seconds for its model. Until the model has loaded, clips are saved unchecked, as they already were when the download failed. Clips without speech may be kept until it loads.
