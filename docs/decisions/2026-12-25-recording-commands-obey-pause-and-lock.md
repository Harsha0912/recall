# Recording commands obey Pause and the lock

December 25, 2026

`recall audio record` saved microphone clips for up to an hour after someone paused Recall or locked the screen, and `recall capture --interval` went on saving screen text. Both write to the same history as the app. The commands never looked at the saved switches.

Now both look at the saved pause, a pause the app couldn't save, and whether macOS says the screen is locked or another user is active. The audio command also looks at the microphone switch, and the capture command at a sleeping display.

- **`recall audio record` ends.** A recording that only goes quiet would keep the microphone open. After a pause, the sound it still held is thrown away. After a lock, microphone speech from before is kept. System audio from the last 2 seconds or so is lost, as at every other end. With both streams, a microphone that is switched off stays closed and system audio goes on.
- **`recall capture --interval` waits** and goes on after Resume, unlocking or waking the display. It has no end of its own, and it holds nothing open.
- **`recall audio record` and `recall capture --once` don't start** while Recall is paused or the screen is locked, and `--once` also not while the display is asleep. An explicit command used to win over an earlier pause. Now the pause wins, because a program can start the command too.
- **A timed pause ends for the commands when its time is up,** also while the app is closed and can't clear it.
- **A switch file that can't be read** counts as paused, as in the app.
- **A choice nobody has made** counts as paused, or as microphone off, only if the app has run with this data folder. A throwaway folder still records, also after `recall pause` and `recall resume` there. If the switch file disappears while a command runs, that counts as paused.

## What stays

- A clip the command had already saved stays after a pause, also one from the last minute. The app deletes those from its own recordings if they still wait for their words.
- **Delete Recent in the menu tells only the app's own recorders.** Sound the audio command still holds, or a screen being read at that moment, can be saved after it. `recall delete` does reach the command, unless the app is closed and the folder has no `control.json`.
- If macOS says nothing about the session, for example over SSH, that counts as unlocked.
- On a Mac without any display, macOS gives the same answer as for a sleeping one, so `recall capture` probably saves nothing there.
- The screen saver alone doesn't stop the commands. The app hears about it from a macOS message.
- `--stream system` records without Call Mode, as before.
