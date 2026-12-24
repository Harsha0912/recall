# Start again by itself when the database can open

## Problem

Recall opens its database once at launch. If the disk was full, SQLite could not create its journal files and the open failed. A lock held by another process for more than five seconds had the same result. Recall then showed "Database Unavailable" and recorded nothing until someone chose Retry or restarted it, even after the disk had space again.

## Decision

After a failure that can clear without the person doing anything in Recall, housekeeping tries the same start every 30 seconds. `StorageError.canClear` and `StartupRecovery.canClear` list those failures: a busy or locked database, a full disk, and a file that could not be read or opened. The error and the Retry button stay in the menu until a try succeeds or an upgrade starts reporting progress. A successful start follows the saved pause and other switches like any other start.

A Keychain error, a wrong or missing key, a damaged or newer database and a failed copy before an upgrade still wait for the person.

## Limits

- `StartupRecovery` remembers which database file was there before the first try. If it is missing or replaced, Recall does not try again by itself, because a new empty database would leave the saved media without rows, and the media sweep deletes files without rows, except recordings from an earlier history. It checks the file again after opening and before the sweep. An empty file does not count as a database, also when it was emptied after the first check: Recall looks at the size before each try, and again at the stored version while it holds the schema lock. Opening normally tries up to three times when the file changes under it; an automatic start stops at the first change instead. If another Recall process has built a new database in the emptied file, an automatic start stops when sound or video files are saved but the database lists none, so cleanup doesn't see them as leftovers. Without any saved media it cannot tell, and starts. It starts if the database holds text from before the first try, because a database rebuilt since then normally can't: a history with only text and one recording whose row wasn't saved yet is not lost. If the clock went back meanwhile, cleanup still keeps files older than the rebuilt database. An older copy put back in place is treated as in a normal start. It also starts if that database is older than the first try and every file it does not list is from an earlier history, because the sweep keeps those (`2026-12-22-keep-recordings-from-an-earlier-history.md`).
- `RecallDatabase.openExisting` and the second open inside `connect` no longer let SQLite create a file that has gone missing, for any caller. A new or empty database is still created at launch and by Retry.
- If a try fails and a new copy from before an upgrade appeared while it ran, Recall stops trying, so copies cannot pile up. A copy that another Recall process makes between two tries does not stop them.
- An automatic start waits at most 10 seconds for another Recall process that is opening or upgrading the database, then leaves it to the next try, also when that process made a copy meanwhile. Launch and Retry wait as long as it takes.
- An automatic try asks the Keychain not to show a prompt. If the Keychain refuses, the tries stop. After an automatic start, the media key also cannot show a prompt until Recall restarts. If that key needs one, sound and video are not saved until then, and the menu shows a warning once a save fails.
- While a try runs, an update does not restart Recall, and a click on Retry runs once the try ends, but only if the same database is still there. A start that finishes after Quit does not begin recording.
- `2026-12-17-roll-back-a-candidate-whose-database-never-opened.md` says a failed app waits until someone chooses Retry. For the failures above it no longer does. That early check decides at about 20 seconds, before the first automatic try.
- A first launch that could not create its database still needs Retry.

## Where to look

- `Sources/RecallKit/StartupRecovery.swift`
- `AppDelegate.start(automatic:)` and `AppController.retryStartupIfDue`
- `Tests/RecallKitTests/StartupRecoveryTests.swift` holds a real lock on the database, then checks that the saved history is found again. It also moves the file just before the open and while another Recall process finishes starting, and checks that no new file appears.
