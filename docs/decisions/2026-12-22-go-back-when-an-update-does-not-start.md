# Go back to the previous version when an update doesn't start

Sparkle swaps the app in one step, starts the new version and deletes the old one. It doesn't check that the new version works. A release that crashed at launch would have left people without Recall until they downloaded it again.

## What happens now

1. When an update is ready to install, Recall keeps a copy of the running app in `update-way-back` in the data folder. On APFS this is a clone, so it is quick and uses little space at first. The signature is checked before and after copying. Without a good copy, Recall doesn't restart for the update and says why.
2. Just before the restart, Recall starts `recall update-guard` from that copy, in its own session, so it outlives the app.
3. The guard waits for the old app to quit and for Sparkle to finish. The update counts as started once the new app has its library open for 30 seconds. The guard then deletes the copy and exits.
4. If the new app isn't running, the guard opens it once more. If it stops again, freezes for five minutes before its first status, or can't open a library that was open before the update, the guard puts the copy back with one atomic swap and opens it.
5. Recall shows what happened for a day. It doesn't install that version by itself again. Update Now still can.

If the install itself fails and Recall isn't running, the guard opens the version that is there. If the update falls through while the old version keeps running, Recall ends the watch, so quitting later is respected.

## History comes first

The guard compares `RecallSchemaVersion` in both apps. If they differ, or it can't read the new one, it never goes back, because the new version may have changed how history is stored. It keeps the new version and shows a message instead. The same goes for settings. If `config.json` or `control.json` holds something this version can’t read, it stays away, because it could record or share something the person had since kept out. Recall already refuses a `config.json` with a name it doesn’t know, except inside the list of apps hidden for a while. In `control.json` only top-level names and unreadable values are noticed. A release that adds a name in either of those places must not rely on going back. Going back never touches the data folder’s history or settings.

When `control.json` is missing, or has no answer for pause or screen video, going back is still safe. The guard only puts back the version it came from, and every version with this guard counts a missing answer as paused, or as video off. A test checks that.

A pause that Recall holds only in memory, because it couldn't be saved, would end if the app were replaced. The app then tells the guard, which neither stops nor replaces it. The guard also doesn't replace it when the data folder can’t be written to, because a setting could be out of date then.

If an app stops while a pause isn't saved, the guard doesn't open it again, because it could start recording. Recall then stays closed and a message says so. After any other crash it is opened again, because a closed Recall records nothing.

The app tells the guard in two ways. It sets `holdsUnsavedChoice` in its status, but a full disk can stop that file too. So it also sets a value with `notify_set_state`. That needs no disk space, and it lasts after the app is gone, because the guard listens to the same name. The name holds a hash of the data folder's path, and only the same user can set it. Later versions must keep that name and its value, 1, because the old version listens for them. A test keeps the name.

Recall starts helpers from its own program file, such as the Remote MCP link. A process whose parent runs from the same file is a helper, and the guard looks past it (December 23, 2026). If it finds only helpers, or can't read the parent, it still counts the process as the app, so it never takes a running app for a closed one. After it has stopped the app, it gives leftover helpers up to 5 seconds before it refuses. The guard of 1.0.1 can't do this yet; see [The Remote MCP link waits for the update guard](2026-12-23-the-remote-link-waits-for-the-update-guard.md).

The guard never opens the library or reads the Keychain. Signed releases are all on schema 10 today, so this doesn't happen yet. Before the first release that changes the schema, Recall must also say so before the update starts.

The guard is the old version and reads the new version's `app-status.json`. It uses only `pid`, `writtenAt`, `databaseOpen`, `keychainBlocked`, `holdsUnsavedChoice` and `state`, and a value it doesn't know never counts as a failure. A release that stops writing `databaseOpen` is left alone, but the guard can't tell that it works and stops watching after 30 minutes. A release that stops writing the file would be taken for one that never started. A test keeps the names. It tells the new copy's status from the old one's by `pid`, because the clock can move back during an update. `writtenAt` counts only when both have the same number, or the file has none. It knows the old app by its process number and the exact time it started.

## If neither version works

The guard also watches the old version after putting it back. If that one doesn’t work either, it shows a message that nothing is being recorded. Every message about a failed way back says so too.

The guard only puts back the exact app it runs from itself, so another program can’t use it to install something else. It must run from the copy inside the person's own data folder, which it finds from the user account, not from an option or a setting another program could pass. In a signed copy, every app it accepts must also be Recall from the same signer. The copy is checked again right before the swap and once more after it, and a wrong one is swapped out. An older genuine Recall on the same schema would still pass. A program that changes these files at exactly the right moment could still win that race. There is only ever one copy, and it is deleted once the update works.

## Limits

- If the Mac loses power or the person logs out before the guard finishes, nothing watches the next start.
- An update that installs when Recall quits, without a restart, isn't watched.
- A slow start is never interrupted. That includes waiting for a Keychain answer, and a Keychain that is locked or was denied. After 30 minutes the guard stops watching without a message, and Recall's own menu shows the state.
- If the old app keeps running for an hour after the restart began, for example because someone canceled the quit, the guard stops watching. The update then installs at the next quit without a way back.
- If someone installs a Recall by hand during the watch that is older than the rule about missing answers, the guard may open it once, and it would read a missing answer as recording.
- Quitting Recall on purpose ends the watch, also when its library didn't open. The person may be copying their history to safety then, and nothing should open it meanwhile. That version isn't replaced afterwards.
- If the new app was moved, renamed or deleted during the watch, nothing is put back.
- If only the connection to Sparkle's installer breaks, Recall takes the update as fallen through and ends the watch. The installer may still install it when Recall quits. That one isn't watched.
- If the guard can't start, or refuses to watch, the update goes ahead without it. The log says so.
- A copy left behind, for example after an update that installed when Recall quit, is deleted the next time Recall starts. It stays while a guard runs from it. A guard needs a moment to start, and the new version can start faster than that.
- If the data folder and the app are on different disks, a power cut right after going back could leave a damaged app. History isn't affected.
- Other settings files aren't checked, only `config.json` and `control.json`.
- If Sparkle's installer never ends, the guard tries twice, about 10 minutes apart, and then shows the message that nothing is being recorded.
- If the disk fills up after an unsaved pause was reported, and the person then resumes, the old report can keep Recall closed after a crash. A message says so.
- Recall has no check for a second running copy. A second copy on the same data folder also overwrites what the first one reported about an unsaved pause. The guard looks for one right before it swaps.
- With `RECALL_DATA_DIR` set, no copy is kept and nothing is watched, because the app restarts without that setting.
- Someone whose account can't change the Applications folder gets the message instead of the old version.
- Only a Developer ID build can prove that macOS lets the guard replace the app without asking.

See `UpdateWayBack`, `UpdateWayBackWatch`, `UpdateWayBackGuard` and `UpdateWayBackKeeper`.
