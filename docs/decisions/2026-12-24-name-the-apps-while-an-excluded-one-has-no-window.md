# Name the apps to record while an excluded one has no window

December 24, 2026

Call Mode records every app and tells macOS which ones to leave out. macOS can only leave out an app it lists, and it doesn't list one without a window. So while an excluded app ran without a window, such as a password app in the menu bar, Recall muted every app while the excluded one played. If macOS showed no sound process for it, that lasted as long as the app ran.

**Now Recall turns the question around in those moments:** it names the listed apps that aren't excluded and records only those. The excluded app is never named. Meeting notes already record this way, with one app.

**Only where everything was muted before**

- The excluded app has no window, and macOS shows no sound process for it, or two checks at least a second apart found it playing. After a shorter sound everything stays as it was. Once apps are named, that stays so until the excluded app is silent at a check, gets a window, quits or becomes unclear.
- macOS 26.6.2 and newer versions of 26 only, because 26.6.2 is where it was measured. Other versions mute as before.
- If it isn't clear which process the excluded app is, or the processes that started it can't all be read, everything stays muted. The same goes if they can be read only in part for another excluded app or for Recall. That can happen with programs started from Terminal.
- A browser window that Recall can't check still mutes everything while that browser plays.

**Not named**

- an excluded app, its helpers by app ID, and every app above or below it in the chain of parent processes.
- an app without an ID, or whose chain can't be read to its end
- a process number that is listed twice
- Recall itself, and an app that started it

**When the list changes**

- An app that quits or closes its last window normally costs nothing. The list stays as it is until another app has to be added, or the capture seems stuck.
- An app that opens is added at the next check. Sound from the start of that check, or a quarter of a second before the change if that is earlier, until one second after it is thrown away, for every app.
- If an app that was named isn't allowed any more, or the excluded app wasn't watched before the change, the sound that still waits is thrown away too, up to 2 seconds after the change. The same goes for a change that fails.
- If an app closed all its windows and opens one again, the list doesn't change. Whether macOS then still lets its sound through wasn't measured.

**What it costs,** only in moments when all of it was lost before: apps that have no window themselves, the first moments of an app that was just opened, and perhaps the Mac's own sounds. When an excluded app that macOS shows a sound process for starts to play, about 3 to 5 seconds pass before the others are recorded again. When it falls silent, about 3 to 5 seconds are lost again. If it opens a window or quits, it is about one second, but up to 10 if apps were named only shortly before. If it quits in the middle of a check, it can be a few seconds. Nearly all of that was muted before. New is about one second each time naming ends.

**Measured** on one Mac with macOS 26.6.2, with made-up apps and tones: apps that weren't named stayed out, also with sounds of 0.4 seconds. Named apps came in, Safari too. Sound around each change is thrown away.

**Not proven:** every other macOS version, FaceTime, a real password app and the real app. The tests use a made-up sound source.
