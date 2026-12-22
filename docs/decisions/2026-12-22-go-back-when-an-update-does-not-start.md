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

The guard never opens the library or reads the Keychain. Signed releases are all on schema 10 today, so this doesn't happen yet. Before the first release that changes the schema, Recall must also say so before the update starts.

`databaseOpen` in `app-status.json` is a contract between versions. A release that stops writing it would be taken for one that never started. A test keeps its name.

## If neither version works

The guard also watches the old version after putting it back. If that one doesn’t work either, it shows a message that nothing is being recorded. Every message about a failed way back says so too.

The app gives the guard the signature hash it expects, so a changed copy or record is refused. There is only ever one copy, and it is deleted once the update works.

## Limits

- If the Mac loses power or the person logs out before the guard finishes, nothing watches the next start.
- An update that installs when Recall quits, without a restart, isn't watched.
- A slow start, such as one waiting for a Keychain answer, is never interrupted.
- With `RECALL_DATA_DIR` set, no copy is kept and nothing is watched, because the app restarts without that setting.
- Someone whose account can't change the Applications folder gets the message instead of the old version.
- Only a Developer ID build can prove that macOS lets the guard replace the app without asking.

See `UpdateWayBack`, `UpdateWayBackWatch`, `UpdateWayBackGuard` and `UpdateWayBackKeeper`.
