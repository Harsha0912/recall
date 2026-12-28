# A lock and sleep stop saving at once

Recall stops recording when the Mac locks or goes to sleep. Both signals went through the app's main thread first. If that thread was busy, the recorders went on until it answered, and what they recorded was kept.

Sleep had a second gap. Only the Mac's sound stopped right away. The microphone, pictures and window text went on until their own part had stopped, one after another.

## What happens now

`EarlyStop` notes when the Mac was locked or asleep, without the main thread. It refuses what is new. The main thread still handles the lock and the sleep as before and stops the recorders in order.

- **Lock:** Recall asks macOS whether the screen is locked. Arriving sound asks at most every 0.1 seconds while macOS answers, and never waits for the answer, also while it is held for a privacy check. Pictures and window text ask each time and wait.
- **Sleep and waking:** both signals arrive on a queue of their own. Recording also goes on after waking if the main thread still hangs, except the other side of a detected call, whose permission runs out.
- **Sound is judged by when it reached Recall, minus its length,** not by when it is sorted. So sound from before the lock is kept, also if a privacy check releases it later. Once the main thread has handled the lock, held sound is dropped, as before.
- **The open sound clip is saved when the first sound is refused,** without waiting for the main thread. The other side of a detected call can be saved this way too, if the call's permission still holds, but normally not during [an unclear moment of the call](2026-12-23-keep-a-calls-sound-through-an-unclear-moment.md). Handling the lock would have discarded it. If the call ended just before the lock and Recall hadn't noticed, that clip can hold about 2.5 seconds from after the call. A clip under 1 second is dropped, as at every stop.
- **The end of a call:** its checks don't change. If something audible from the other side was refused before the call ended, the call counts as incomplete.
- **Window text is checked again after each read.** If the Mac locked or went to sleep during the read, that text isn't saved. If the lock comes after this check, while the read is already being saved, that read can still get through, with text from before the lock. If a read is dropped and [nothing can be saved any more](2026-12-24-keep-sound-and-video-when-nothing-can-be-saved.md), the sound and pictures from that time are kept only up to the look before it.

There are no new files, fields or settings.

## Limits

- A lock counts from the first question that macOS answers with "locked". Sound from between the real lock and that question can still be kept, usually about 0.1 to 0.3 seconds. While an answer is late, no new question is asked, and sound that is already in the open clip by then is kept. So it can be longer. If it never answers, sound goes on until the main thread handles the lock, as before. Pictures and window text then wait for the answer, without a time limit. The video recorder waits with them. If Recall quits during that wait, the open video can be lost.
- This needs a macOS that says whether the screen is locked. If macOS never says so, only the notice counts, as before. If macOS gives no session information at all, nothing changes: a lock that was noted stays noted. Information without the lock key counts as unlocked.
- If a slow answer is "locked", sound from between the question and the real lock that is still waiting is missing too.
- A piece of sound that reaches Recall late counts as later than it was. For the microphone that is usually about one buffer, 0.1 to 0.2 seconds. For the Mac's sound it wasn't measured.
- The open video isn't closed early. It stays in memory until the main thread answers or the Mac is back, so it is lost if the app dies first.
- Pictures and window text are judged by the state when they arrive. One that began before or during a lock or sleep and arrives after the Mac is back is kept.
- A lock or sleep is forgotten 10 minutes after it ended, once another begins. Sound that waited longer than that is kept.
- If a question never returns, pictures and window text stay off until macOS answers or Recall restarts. Sound comes back when the main thread handles the unlock, but later locks then wait for the main thread again.
- Recall's own windows stop early only for sleep. For a lock they wait for the main thread. The text is what the window showed before.
- A picture that is still being checked when the lock or sleep begins is dropped, unless the check ends after the Mac is back.
- If a call has just ended when the Mac locks and the main thread hangs, the call's last clip can get other speaker labels. Its sound and words are kept.
- Window text that appeared just before the lock can be missing if the Mac locks during that read. The same goes for text read while the display goes to sleep or the screen saver starts.
- If the main thread hangs across a whole lock and unlock, one still picture can be missing until something on the screen changes.
- If a whole lock and unlock, or a sleep and waking, passes before Recall looks at the screen again, words read from a picture before it can still be saved, with the time of the next look. That needs a very short lock, a busy main thread or a slow change in the recorders.
- Once Recall is quitting, a lock still counts at once for sound, pictures and window text. Recall's own windows no longer hear of it, and nothing hears that the Mac goes to sleep. What hasn't stopped yet goes on until its turn.
- Right after an unlock that the main thread hasn't handled yet, about 0.1 seconds of sound can be missing, longer if macOS answers late or not at all. Pictures and window text are off for that time too.
- If the sleep signal can't be registered, the older notice through the main thread is used, as before.
- The screen saver, another user and a sleeping display still go through the main thread.
- If the main thread hangs across a sleep and the Mac wakes with its display off, recording can go on, as before.

## Cost

One question takes about 0.06 milliseconds, with about 0.03 milliseconds of processor time, measured on a busy Mac. Sound asks at most 10 times a second in all while macOS answers. If it gives no answer, sound asks again with the next buffer. Battery use wasn't measured.

## Not chosen

- **Closing the old gate earlier.** The checks for a call's last words use it, so they would fail more often. And only the main thread could open it again after waking.
- **Cutting saved clips at the time of the lock.** Refusing the sound is simpler.

## Where to look

`EarlyStop.swift`, `drain` in `StreamRecorder.swift`, `readOnce` in `CapturePipeline.swift`, `powerChanged` in `SessionWatcher.swift`. `LateLockTests` holds the main thread, so it runs alone.
