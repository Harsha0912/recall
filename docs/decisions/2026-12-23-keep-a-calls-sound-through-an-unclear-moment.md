# Keep a call's sound through an unclear moment

December 23, 2026

Recall checks about once a second whether the accepted call is still on. If one check was unclear, the others' sound ended, and with **Always** it stayed off for the rest of the call.

This replaces two rules in [Save the last words when a detected call ends](2026-12-21-save-the-last-words-when-a-call-ends.md): that an uncertain answer is always the end of a call, and that a slow answer throws the open clip away. It also changes how long a call's approval can last in [A call that starts during a stuck privacy check](2026-12-22-a-call-that-starts-during-a-stuck-privacy-check.md).

## What happens now

A confirmed Teams, Webex or Zoom call may be unclear for up to 5 seconds, counted from the last confirmation. New sound still goes through the usual privacy checks, and then waits in memory:

- If the call is confirmed again, the waiting sound is saved with the rest. The next privacy check hands over everything it has cleared, up to the last confirmation, also if the call is unclear again by then. So answers that keep changing don't let the wait grow.
- If it isn't, the sound ends, and what was heard after the last confirmation is cut off.

Only answers that say nothing about the call itself may pass this way: a list that couldn't be read, the call app not found for a moment, a program without an ID, another program with an open microphone, two readings that differ, and a right answer that took a second or more.

**Google Meet doesn't wait.** Its sound and notes still end at the first unclear or slow answer. If your settings include private windows, Recall records the whole browser for a Meet call, and after an unclear moment it can take an old room or a finished call for the accepted one. Recording a call without a yes is worse than losing sound. Meet can get its own rule later.

## What still ends the sound at once

- a pause, a lock, sleep, stopping the notes, or turning that app's notes off
- a window or site that the privacy check rules out for this sound
- excluding the call app
- a lost permission
- another call, or a second call program that uses sound
- the call's own signs missing, or the call app no longer using a microphone
- a clear answer that the call is over, also a slow one

A new call still needs a clear answer before any sound is recorded. If no check finishes for 2.4 seconds, the sound ends and the open clip is thrown away.

The log says `call sound kept through an unclear moment;` and the last reading that was unclear, in fixed words.

## Limits

- Some stops during an unclear moment, or before the next privacy check after it, lose all of the call's sound that isn't saved yet: what was waiting, and up to about 30 seconds of the open clip from before that, or more if the database was busy just then. These are a pause, a lock, sleep, the screen turning off, the screensaver, another user, stopping the notes, changing that app's setting, turning on Call Mode, a privacy rule, a lost permission, a failed privacy check or recording, quitting Recall, and 2.4 seconds without a finished check. It can also happen when the call app quits. Before this change, the part from before the last confirmation was usually saved at the first unclear answer, unless that answer was slow. A pause could still remove it.
- [A lock stops new sound at once](2026-12-24-a-lock-and-sleep-stop-saving-at-once.md) and can save the call's open clip, but not during an unclear moment: the waiting sound isn't handed over, so it doesn't close that clip, and the loss above still applies. If the lock came just before the call's last confirmation, the sound between the two is still handed over and refused. Then the clip is closed and saved. What was heard after the lock isn't saved, also if the call is confirmed again, apart from the first moments that note names.
- Notes that use only the microphone don't wait. They still end at an unclear answer, as before.
- While another program holds a microphone, Recall can notice a second call program, or a call app that no longer uses one, up to 5 seconds later.
- If the call app lets go of the microphone for a moment, for example when changing to AirPods, the sound still ends.
- If every answer is right but slow, the 5 seconds aren't restarted, and the sound ends.
- If two slow answers follow each other after the wait, or in a Google Meet call, the end of the call may not be saved.
- Another program that keeps a microphone open for 5 seconds still ends the sound.
- Teams and Webex calls are known only by their app. If somebody leaves one call and joins another within those seconds, and every check in between is unclear, Recall takes the second for the first.
- A clip made from sound handed over before the first unclear answer stays saved. It can hold up to about a second heard after the last confirmation, rarely up to 2.4. Sound handed over during the unclear moment ends at the last confirmation.
- If the call ends while a privacy check is running, the last few seconds that no check had cleared yet can be lost, as before. The review then says it's incomplete.
- If a sign of the call is missing for one check, the sound still ends. Nobody has seen yet whether that happens in the middle of a real call.
