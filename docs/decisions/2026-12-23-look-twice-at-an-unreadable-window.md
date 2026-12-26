# Look twice at an unreadable window

December 23, 2026

While Recall records a call's sound, it checks every few seconds that no private window or blocked site can be heard. It reads the list of windows, then the browser's own titles, and matches the two. If a title changes in between, such as a countdown, the window counts as unreadable. One such miss ended the others' sound for the rest of the call.

Now Recall reads the windows and titles once more, right away, when unreadable windows are the only reason to stop. If the second look is clear, the call goes on. If it isn't, the sound ends as before.

- **What never gets a second look:** a private window, a blocked site, an excluded app, a missing window list or missing Accessibility access. Any of these beside an unreadable window counts too, if it alone would stop the call.
- **Sound around the miss is thrown away.** Everything no check had cleared yet, and everything heard until the second look has finished, is dropped. So is late sound: after a miss Recall refuses everything macOS recorded before the next piece arrives, as after a pause. So a page that was open for just that moment isn't kept. Hanging up during the second look drops it too. Each miss costs up to a few seconds of the others' words, so a title that changes every second can cost that many times in one call.
- **The second look decides alone.** It reads everything again, so a private window that opened in between ends the call's sound.
- A pause, a lock or a lost permission between the looks ends it as before.
- Both looks share the check's limit of 5 seconds. If they take longer, the sound ends as before.
- Call Mode isn't changed. There a miss only mutes until the next check.

A title that changes many times a second can still miss twice and end the sound. So can a browser window that isn't on screen, for example on another Space, if its title changes while Accessibility can't read it. With Safari, that ends a call in any app.

**Not proven:** this was found by reading, and the tests use made-up windows. How often a real title changes between the two reads isn't measured. A new log line, `unreadable window looked up again`, shows each second look.
