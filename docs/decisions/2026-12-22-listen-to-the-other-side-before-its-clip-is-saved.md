# Listen to the other side of a call before its clip is saved

This extends [Match each clip with the words around it before saving](2026-12-22-match-each-clip-with-the-words-around-it.md). In a call, one side's clip can be ready to save while the other side is still being recorded. The words that say a password is coming can be in that unfinished clip.

## What we chose

- **Listen first.** Before a clip with words is saved, `StreamWorker` asks the other side's `StreamRecorder` for speech it has not saved yet. It transcribes that speech from memory, up to 12 seconds before the clip's first words, and matches the clip with it.
- **Only when there is something to hear.** If the other side has no speech from that time, the clip does not wait. Call audio still waiting for its privacy check is not listened to until it passes, and a meeting that is ending is not listened to until its clip is saved.
- **In memory only.** `UnsavedSpeech` and its words are used for one clip and then dropped. They are never written to a file, a log, a status text or `HeardWords`. A failure to transcribe them is not reported, because the same speech is transcribed again when its own clip is saved.
- **A copy ends with the right to save.** Every copy carries a check. Pause, lock, sleep, quit, and a delete close it as soon as the recorder hears of them. So does a call audio filter that starts leaving out more, for example because an excluded app opened. While the filter leaves out everything, nothing is listened to. The same goes for a source that is still closing, for example after a pause that macOS is slow to answer. The check runs before listening, after listening, and right before the words are used. The sound itself is freed when the listening ends.
- **A limited wait.** One clip waits up to about 10 seconds in total for the other side, plus the time the speech model needs. When that runs out, the clip is saved with what is known. Until the other side answers in time again, later clips wait about 2 seconds.

## What it costs

- Some call audio is transcribed twice, at most the last 12 seconds before a clip's first words and the clip's own length each time.
- A clip in a call can appear later.
- This is best effort. It can miss some words, and then a spoken password can still be saved.

## Where to look

- `Sources/RecallAudio/UnsavedSpeech.swift`
- `Sources/RecallAudio/StreamRecorder.swift` (`unsettledSpeech`)
- `Sources/RecallAudio/StreamWorker+WordsBefore.swift`
- `Tests/RecallAudioTests/ClipEndTests.swift`
