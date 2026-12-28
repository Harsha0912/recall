# Recording commands follow the list of left-out apps and websites

December 25, 2026

`recall audio record` and `recall capture` read the settings before they opened the history, and never again. An app or website someone left out while the history was opening, or while the command ran, was still recorded: for up to an hour of sound, and until Control-C for `recall capture --interval`.

- **Both read the settings again after the history is open.** Broken settings still stop them before that, so they don't create a history first.
- **`recall capture` looks at the file before every picture.** A picture is saved only if the file is still the one it was read with.
- **`recall audio record` looks four times a second and before every check of the computer's sound.** A new app on the list starts that check at once, as in the app. A recording with only the microphone doesn't need the list.
- **If the file can't be read when the audio command starts, it ends.** While it runs, a check of the computer's sound without readable settings mutes that sound, and a second failed look in a row ends the command: it throws away the open sound and prints the usual message about the settings file. One failed look isn't enough, because an editor can empty the file for a moment. With both streams, the microphone goes on until the end. The capture command prints it and tries again at the next picture. The same goes for a file that disappears, if Recall had noted that there was one or it held apps or websites of your own.

## What stays

- Only the list of apps and websites is followed. Other settings, such as the ones for private windows, count from the next start, as in the app.
- If the file was already gone before the command started, the command stops if [Recall had noted that there was one](2026-12-24-a-missing-settings-file.md). Otherwise it uses the standard settings.
- `recall retention` has the same fault and gets its own change.
