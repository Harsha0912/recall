# No quit throws away edited meeting notes

Only the two Quit items in the menu asked before throwing away edited meeting notes. `recall quit`, the installer, logging out and shutting down discarded them. This replaces that limit in [`2026-12-21-ask-before-closing-edited-meeting-notes.md`](2026-12-21-ask-before-closing-edited-meeting-notes.md).

A person who chooses Quit in the menu is there to answer, so Recall asks and then quits, as before. Every other quit is refused at once while the notes have edits that were not copied. Recall shows the notes with the same three choices and says why it didn't quit. Recall is rarely the active app then, and macOS keeps the active app's windows on top, so the notes float above other windows until there is an answer. That includes a shared screen. Copy or Discard only closes the notes. Recall never quits later because of an old request: an installer or updater may have stopped waiting, and nothing would open Recall again.

Nothing stops before the answer. Recall keeps recording for as long as the question is open, and after Cancel. A repeated request shows the question again. Without uncopied edits, quitting works as before.

`recall quit` hears about the refusal through `quitRefusedAt` in `app-status.json`, and fails at once with what to do. The installer waits its usual 60 seconds, changes nothing and mentions the notes. A logout, restart or shutdown stops at once, and macOS says Recall interrupted it.

The local updater records that it is about to stop Recall before it asks, and a refusal after that would leave it stuck. So Recall reports that it is not ready to update while notes have uncopied edits, and the updater waits and tries again later. Two gaps remain, and either can leave it stuck until Recall next quits: edits made in the few seconds between that report and the request, and a rollback, which does not check the report.

## Why not answer macOS later

AppKit lets an app answer "later" and keep a logout waiting. From reading AppKit in macOS 27.2, a second `terminate` during that wait quits at once without asking, which would lose the notes and skip saving. A second quit event appears to crash the app. That wait would also block an open Recall alert.

## Limits

Force Quit, a crash or a power cut still loses the notes. So does `scripts/uninstall.sh`, which stops Recall after 15 seconds and can also lose the last sound and video that weren't saved yet. Locking the Mac no longer loses them, except when Recall quits before the unlock: see [`2026-12-22-keep-edited-meeting-notes-while-locked.md`](2026-12-22-keep-edited-meeting-notes-while-locked.md). `recall quit` closes AI connections before it asks the app, so they are closed even when Recall refuses. A signed update waits to restart Recall while the notes have uncopied edits, on screen or kept during a lock. If the first edit comes after the restart was handed to Sparkle, Recall keeps running and the update installs at the next quit or retry. More than an hour later, it installs without the automatic way back.

See `AppDelegate.applicationShouldTerminate`, `MeetingNotesWindow.refusesToQuit` and `Tests/RecallAppTests/MeetingNotesCloseTests.swift`.
