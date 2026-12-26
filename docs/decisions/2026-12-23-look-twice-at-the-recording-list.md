# Look twice at the recording list

December 23, 2026

While Recall records a call's sound, it asks macOS every few seconds which apps can be recorded. The call app must be in that list exactly once, with the same process ID and the same app ID. If a single answer was wrong, the others' sound ended for the rest of the call.

Now Recall asks once more, right away, if the call app is missing, has no ID, has another ID or is there twice. If the second answer isn't right either, the sound ends as before. So another app that really has the call app's process ID still ends it.

No sound is let through in between. Recall holds new sound until the whole check has passed, and the privacy check of the windows comes after the second look. A pause during the second look ends the call's sound.

The privacy check of the windows gets a second look only when a window couldn't be read; see [Look twice at an unreadable window](2026-12-23-look-twice-at-an-unreadable-window.md). If it still mutes every sound or the call app, the call's sound ends at that check, as before.

**Not proven:** one made-up call on macOS 26.2 lost its sound at one of these two checks. The log didn't say which one, and a wrong list has never been seen. A new log line, `call app looked up again:` with the reason, shows each second look, also when it saved the sound.
