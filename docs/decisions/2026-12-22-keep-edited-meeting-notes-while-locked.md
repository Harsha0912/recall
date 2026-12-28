# Keep edited meeting notes while the Mac is locked

Locking the Mac threw away meeting notes that were edited but not copied. So did sleep, the screensaver, another user, and the screen turning off by itself. That was deliberate: [`2026-12-21-ask-before-closing-edited-meeting-notes.md`](2026-12-21-ask-before-closing-edited-meeting-notes.md) says a lock clears the draft without waiting for an answer. But a screen turns off after a few idle minutes, and nobody expects that to cost them their notes.

## What changes

The page still closes at once and its draft is still cleared. Before that, Recall now keeps the person's edits in memory. Recall never writes them to disk, though macOS can save memory to disk when it sleeps or runs low. The page opens again, without taking the keyboard, only when the same history is open and the session has been confirmed unlocked for two seconds. The wait is for a lock that macOS reports late, just after the screen comes on. **Review Last Meeting…** and quitting don't wait: a quit brings the page back first, then asks or is refused as usual.

What stays in memory:

- the title, names, notes and added lines the person typed
- a Calendar suggestion only if the person changed it
- lines the person reworded, without the original quote
- for each quote, its place, its checkbox and which transcript line it came from, without its words

Quotes are read again from the history after the unlock, through the current hide rules. A quote or reworded line whose transcript line is now hidden or gone is left out, and the page says so, also after another lock. Notes can't be copied until the quotes have loaded, so a failed load never copies half a page. The one exception is a missing settings file: then the typed part can be copied, and the page says what is left out and stays open. Calendar suggestions the person didn't change are left out, and the page says how to add them again. If Calendar access was removed, changed suggestions are left out too, with the same message.

Untouched notes, and notes whose exact text is still on the clipboard, are not kept.

## What doesn't change

- A changed hide rule, lost history or lost access while the Mac is unlocked still clears the draft.
- Delete Recent and `recall delete` drop the kept edits completely, whatever time they cover. Recall compares the last delete request with the one from when the page opened, so a request it has not handled yet counts too. A page that is open when the request arrives closes as well, unless the control file couldn't be read when the page opened. Such a page still closes when Recall handles the request, but it can miss one made just after the Mac wakes. If Recall can't read the last request, the page stays closed.

## Limits

- The person's own words can repeat what was said. A reworded line can still hold most of a quote, and a changed suggestion most of an invitation. Recall can't tell, so these words stay in memory while the Mac is locked.
- A page that comes back opens in front of other windows, even if it was behind them, and can show on a shared screen. A minimized page stays minimized, unless a quit or **Review Last Meeting…** brings it back. If too little of its title bar would be on a screen, Recall centers it. That can also happen when an external display is slow to return.
- After a very short lock Recall may be unable to confirm the unlock. The page then waits for the next full lock and unlock, and quitting before that loses the edits.
- If something quits Recall after the screen comes on but before macOS reports a late lock, the page can show until Recall notices the lock.
- If Recall's settings or control file can't be read after the unlock, the page stays closed and **Review Last Meeting…** does nothing until the file can be read. Quitting before that loses the edits without asking. A missing settings file is different: the page comes back, see `2026-12-24-a-missing-settings-file.md`.
- If the control file couldn't be read when the page opened, or was removed since, and history was ever deleted before, a lock can drop the edits. Recall can't tell whether that delete came later.
- Updates wait while edits are kept. Any other quit before the unlock loses them, because the page isn't there to ask. So do a crash and Force Quit.

See `HeldMeetingNotes`, `MeetingNotesWindow.reopen` and `Tests/RecallAppTests/MeetingNotesLockTests.swift`.
