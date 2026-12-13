# Report the audio privacy hold after a window clears

A new browser window can appear in the screen capture list before Accessibility lists it. A controlled playback test tried extra checks after 200 ms and another 500 ms. The original and experimental versions both missed the opening words after one and five seconds. Both recovered the ten-second sample. The extra checks add work and cannot recover discarded samples, so this version omits them.

A browser may be readable again while buffered audio still overlaps uncertain playback. Recall keeps the existing privacy rules and shows a status line until the previous window check stops affecting the audio buffer. It makes no promise that a given delay is sufficient.

See `SystemAudioInput.swift` and `PlaybackSilenceTests.swift`.
