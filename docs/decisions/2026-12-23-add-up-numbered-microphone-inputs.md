# Add up the numbered inputs of a microphone

A sound interface with several inputs can give its channels numbers instead of left and right. `AVAudioConverter` turns those into silence when it makes one channel, and reports success. Recall then said it was recording the microphone and saved nothing.

Tried with a made-up tone on macOS 27.2 and the same converter settings: 2, 3, 4, 6, 8 and 18 numbered channels all came out as exactly zero. Mono and ordinary stereo came through. It wasn't tried with a real interface.

- Recall adds the numbered channels up itself, limits the result to the normal range, and lets the converter change only the rate.
- For numbered channels, a buffer with another number of channels, rate or sample layout than the microphone announced is refused instead of being saved at the wrong speed or level. After 10 seconds without a usable buffer, the status says that nothing is saved. The status doesn't mention a shorter gap.
- It adds instead of averaging. With 14 inputs, an average would make one voice 23 dB quieter, so quiet speech could be taken for silence.
- Channels with names, such as mono, left and right, or 5.1, go through the converter as before. A described layout that macOS doesn't recognize, such as right before left, is added up too, so it can be louder than before.
- If an interface also offers the Mac's own playback as an input, that sound is in the microphone recording too.

See the tests starting with `resampler` in AudioFormatTests.
