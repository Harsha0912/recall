# Ask before closing edited meeting notes

Closing the meeting notes window used to discard typed text without a question. This replaces "Closing the window discards the title, labels and notes" in [`2026-12-19-meeting-notes-review.md`](2026-12-19-meeting-notes-review.md).

The red button, Command-W and both Quit items in the Recall menu now show a sheet when the draft has edits: Copy Notes, Cancel or Discard Edits. Return copies, Escape cancels and Command-Delete discards. An untouched draft closes at once. So does a draft whose exact text Recall just copied, as long as nothing else has replaced it on the clipboard.

Since December 22, edits survive a lock in memory: see [`2026-12-22-keep-edited-meeting-notes-while-locked.md`](2026-12-22-keep-edited-meeting-notes-while-locked.md).

Privacy still comes first. Lock, a changed hidden-app filter, deleted history or lost access clears the draft and removes the sheet without waiting for an answer. The sheet never shows note text. An unanswered Quit is dropped. The question is a sheet because an app-modal alert would stop the timer that checks access.

Recall still writes no draft to disk. An update restart, `recall quit`, logout and shutdown do not ask, because a question there could hold up an unattended quit. They still discard the draft, even with the question open: the sheet sets `preventsApplicationTerminationWhenModal` to false. A Quit confirmed in the sheet starts from the run loop, for the reason in [`2026-12-12-quit-request-runs-from-the-run-loop.md`](2026-12-12-quit-request-runs-from-the-run-loop.md).

See `Sources/RecallApp/MeetingNotesWindow.swift` and `Tests/RecallAppTests/MeetingNotesCloseTests.swift`.
