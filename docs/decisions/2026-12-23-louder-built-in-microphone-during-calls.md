# Make the built-in microphone louder during calls

On the MacBook Air we measured, macOS gave other apps the built-in microphone as three raw channels instead of one while a test program used Apple's voice processing. Calls that use Apple's call mode, such as Safari's, should do the same, but no real call was measured. Recall adds them up (`2026-12-23-add-up-numbered-microphone-inputs.md`). The sum is still much quieter than usual. Now Recall makes it five times louder, 14 dB.

**Measured once** on a MacBook Air with macOS 26.2 in a quiet room, with a small program that used Apple's voice processing and ran Recall's conversion code. Only levels were saved.

| | Usual | Three channels, added up | Five times louder |
|---|---|---|---|
| Average level | -56 dB | -70 dB | -56 dB |
| Loudest 30 ms in the whole run | -50.3 dB | -65.6 dB | -51.6 dB |

- The last column is calculated from the one before. Ten times louder was measured and rejected: the quiet room was above Recall's -50 dB limit for silence in every second.
- Before Recall added the channels up, the same sound became exact zeros. With one channel, nothing changes: the samples are the same bit for bit.
- When the channels changed, the test program's microphone restarted by itself after about a second. Recall waits about as long, and the sound of that second is lost.

**A voice wasn't measured.** In public reports from other apps it is 28 to 40 dB quieter on these channels, with an average level between -59 and -70 dB. Added up that is about -50 to -60 dB, so quiet speech could be taken for silence. Five times louder it is about -36 to -46 dB, above the limit but still quieter than usual. Whether Recall finds the spoken words in a real call is not known.

- Only the built-in microphone with more than two channels is made louder. Everything else keeps its level. A Mac that gives three channels at the usual level would become too loud. None is known.
- The sum is limited to the normal range.
- The log says how many channels the microphone has and how much louder it was made.

See `onlyTheBuiltInMicrophoneDuringACallIsMadeLouder` and `aReportedVoiceNeedsTheGainToPassTheSilenceLimitAndAQuietRoomStaysBelowIt`.
