# Say which check stopped a call's sound

December 23, 2026

In a made-up call on macOS 26.2, the others' sound stopped in the middle, and Recall's log didn't say which check had stopped it. Several checks can do that, and one refusal ends the sound for the rest of the call.

Now Recall writes one line to macOS's log when a check stops a call's sound: `call sound stopped:` and a fixed sentence. The sentences are in `CallStop.swift`. They tell apart:

- the list of apps that can be recorded: the call app was missing, had no ID, had a different ID or was there twice
- the list of running apps: the call app was missing or had no ID, or it had a different ID or was there twice
- a privacy check that muted every sound or the call app
- an excluded app, a missing permission, a pause or lock, a failed check, a call that wasn't confirmed in time, a recording filter that macOS didn't apply, and a recording that stopped by itself

If a privacy check found windows that stopped this sound, the line adds up to eight of them and counts the rest: the kind of finding, the size, the layer, whether the window was on screen, and whether it had a title. Windows of other apps that didn't cause the stop are left out. The line never holds a title, a web address or the name of an app or person.

Nothing about what is recorded changes. The usual end of a call has its own line and isn't logged here.

What to know when reading the log:

- Quitting the call app can write the line about the list of running apps, because the check can notice it before the call counts as over.
- After a call ends, Recall checks once more before it keeps the last words. If that check fails, its line comes after the one about the end of the call.
- Some stops write no line here: a confirmation that runs out between two checks, a pause that ends the sound before any check runs, and a lock or pause during the last check after a call.
