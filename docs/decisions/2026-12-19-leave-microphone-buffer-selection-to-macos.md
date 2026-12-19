# Leave microphone device buffering to macOS

Asking for a 4,096-frame device I/O buffer was intended to reduce wakeups. It can change the device configuration while another app is listening. Recall now leaves that setting alone. The input tap still requests its own 4,096-frame buffer. The separate software batcher still groups about 100 ms of samples. Smaller hardware callbacks can mean more work, which needs a hardware power comparison.

A successful engine start can leave Recall showing a healthy microphone even if no samples follow. The batcher now retains the most recent buffer and usable-sample arrival times for that start. The next status refresh after a ten-second gap reports missing input or unusable buffers. The threshold allows time for startup and ordinary scheduling delays. The existing five-second housekeeping timer refreshes source status if screen reports have gone quiet. Silent samples count as delivery. Speech detection, preview filtering, deletion and transcription do not decide whether the microphone is delivering audio.

A stall alone does not reopen the device. Reopening can disrupt another client and cannot repair an exhausted system service. Explicit start errors and device changes keep their existing retry policy. These changes do not establish the cause of another app’s voice failures.
