# Go back to the previous version when an update doesn't start

Sparkle swaps the app in one step, starts the new version and deletes the old one. It doesn't check that the new version works. A release that crashed at launch would have left people without Recall until they downloaded it again.

## What happens now

1. When an update is ready to install, Recall keeps a copy of the running app in `update-way-back` in the data folder. On APFS this is a clone, so it is quick and uses little space at first. The signature is checked before and after copying. Without a good copy, Recall doesn't restart for the update and says why.
2. Just before the restart, Recall starts `recall update-guard` from that copy, in its own session, so it outlives the app.
3. The guard waits for the old app to quit and for Sparkle to finish. The update counts as started once the new app has its library open for 30 seconds. The guard then deletes the copy and exits.
4. If the new app isn't running, the guard opens it once more. If it stops again, freezes for five minutes before its first status, or can't open a library that was open before the update, the guard puts the copy back with one atomic swap and opens it.
5. Recall shows what happened for a day. It doesn't install that version by itself again. Update Now still can.

If the install itself fails and Recall isn't running, the guard opens the version that is there.

## History comes first

The guard compares `RecallSchemaVersion` in both apps. If they differ, or it can't read the new one, it never goes back, because the new version may have changed how history is stored. It keeps the new version and shows a message instead. The same goes for settings. If `config.json` or `control.json` holds something this version can’t read, it stays away, because it could record or share something the person had since kept out. Recall already refuses a `config.json` with any name it doesn’t know. In `control.json` only top-level names and unreadable values are noticed. Going back never touches the data folder’s history or settings.

A pause that Recall holds only in memory, because it couldn't be saved, would end if the app were replaced. The app then sets `holdsUnsavedChoice` in its status, and the guard neither stops nor replaces it. The same goes when the data folder can’t be written to, because the status could be out of date then.

The guard never opens the library or reads the Keychain. Signed releases are all on schema 10 today, so this doesn't happen yet. Before the first release that changes the schema, Recall must also say so before the update starts.

The guard is the old version and reads the new version's `app-status.json`. It uses only `pid`, `writtenAt`, `databaseOpen`, `keychainBlocked`, `holdsUnsavedChoice` and `state`, and a value it doesn't know never counts as a failure. A release that stops writing `databaseOpen` is left alone, but the guard can't tell that it works and stops watching after 30 minutes. A release that stops writing the file would be taken for one that never started. A test keeps the names. It tells the new copy's status from the old one's by `pid`, because the clock can move back during an update. `writtenAt` counts only when both have the same number, or the file has none. It knows the old app by its process number and the exact time it started.

## If neither version works

The guard also watches the old version after putting it back. If that one doesn’t work either, it shows a message that nothing is being recorded. Every message about a failed way back says so too.

The guard only puts back the exact app it runs from itself, so another program can’t use it to install something else. In a signed copy, every app it accepts must also be Recall from the same signer. The copy is checked again right before the swap and once more after it, and a wrong one is swapped out. An older genuine Recall on the same schema would still pass. A program that changes these files at exactly the right moment could still win that race. There is only ever one copy, and it is deleted once the update works.

## Limits

- If the Mac loses power or the person logs out before the guard finishes, nothing watches the next start.
- An update that installs when Recall quits, without a restart, isn't watched.
- A slow start is never interrupted. That includes waiting for a Keychain answer, and a Keychain that is locked or was denied. After 30 minutes the guard stops watching without a message, and Recall's own menu shows the state.
- If the old app keeps running for an hour after the restart began, for example because someone canceled the quit, the guard stops watching. The update then installs at the next quit without a way back.
- Quitting Recall on purpose ends the watch, unless its library failed to open.
- If the new app was moved, renamed or deleted during the watch, nothing is put back.
- If the guard can't start, the update goes ahead without it and the log says so.
- If sharing was turned off but that couldn't be saved, it is off only until Recall opens again. That is true for any restart, and the guard doesn't check for it.
- Other settings files aren't checked, only `config.json` and `control.json`.
- If Sparkle's installer never ends, the guard tries twice, about 10 minutes apart, and then shows the message that nothing is being recorded.
- Recall has no check for a second running copy. The guard looks for one right before it swaps.
- With `RECALL_DATA_DIR` set, no copy is kept and nothing is watched, because the app restarts without that setting.
- Someone whose account can't change the Applications folder gets the message instead of the old version.
- Only a Developer ID build can prove that macOS lets the guard replace the app without asking.

See `UpdateWayBack`, `UpdateWayBackWatch`, `UpdateWayBackGuard` and `UpdateWayBackKeeper`.
