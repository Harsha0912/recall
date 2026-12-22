# Save meeting notes in the history database

Meeting notes were never saved, so locking the Mac, a crash or a restart lost whatever someone had typed. They now save themselves about a second after a change, and at least every five seconds while someone keeps typing. A page that is only looked at saves nothing.

## What is stored

One table, `meeting_notes`, in the encrypted history database. Each row holds:

- a random ID, the call's app, start and end, and the first and last edit
- the title, the names and the typed text, also when the title or names came from Calendar
- each line's text and heading, and whether it is ticked
- for each quote: its time, its source, its transcript row number and whether it was reworded. A reworded quote keeps these after the transcript is gone
- marks: Calendar suggestions used, names from an invitation, page edited, quotes filled in, microphone only, sound lost, coverage incomplete, and when Recall noticed the call had ended
- for cleanup: up to when quotes have expired, and when the note was emptied

The table is created with the first saved note. The schema number does not change, as with `backup_retirement`, so signed updates still see the same schema.

## How long it stays

- What someone typed stays until they delete it. This includes a quote they reworded, and a title or names they accepted from Calendar. The original wording is not kept.
- A quote nobody changed goes when the text limit removes its transcript, 90 days by default. The quotes go first, in their own transaction, so a cleanup that is cut short doesn't leave them behind the transcript. Every save leaves out unchanged quotes whose transcript is already gone. A note first saved in the middle of a cleanup can keep its quotes until the next edit or cleanup. A ticked box does not count as a change. If nothing typed is left, the note leaves the menu, and its empty row is removed a week later. The wait means a page that is open at that moment can still save new words.
- When the storage budget removes old text, it also takes only unchanged quotes. That cleanup shares its delete code with Delete Recent, so it says which of the two it wants.
- **Delete Recent** and `recall delete` remove the whole note of any call in that time, and any note edited in that time. It happens in the same transaction as the rest. The question says how many calls lose their notes.
- **Delete Notes…** removes one note and leaves the recording. Other notes keep saving while the deleted text is scrubbed from the file.

A note is identified by an ID that is never reused. Saving a note that has since been deleted does nothing, so an open page cannot bring one back. Each row also remembers up to when its quotes expired, so an open page cannot write those back either. `recall delete` closes the page as soon as the request arrives.

## Who can read it

Only the notes page. No AI tool, server route or `recall` command reads the table or says that notes exist. `recall status --tables` leaves it out, and only the app's own result counts deleted notes. When a quit is refused, `recall quit` says that something isn't saved, not what. Recall leaves meeting windows out when it records its own windows. Quotes said while a hidden app was open are left out when a note is opened. They stay stored, so showing the app again brings them back. A quote someone reworded counts as their own words and stays on the page.

## When saving fails

The page says so, Recall keeps trying, and closing or quitting asks as before. If someone copies the notes after a refused quit, Recall stops asking about that version but still tries to save it. If they then copy something else and Recall quits before a save works, those edits are lost. Checking the clipboard again would make two unsaved notes ask in turns forever. If the Mac locked first, the unsaved note stays in memory, and Recall opens it again before it would quit. Recall waits at most two seconds for a stuck database before it treats a save as failed. Delete Recent drops an unsaved note only if it falls in the chosen time. `recall delete` cannot tell Recall which time it means, so there an unsaved note that was never stored is dropped. If Recall is asked to quit while the Mac is locked, it cannot show an unsaved note, so it quits and that note is lost. Refusing would block a restart nobody can answer. If Delete Recent itself fails, unsaved notes in its time are already dropped.

## Going back to an older version

An older Recall still opens the history. It cannot show the notes, but they stay in the database and are back after the next update. Two limits:

- Delete Recent in an older version does not delete notes. They appear again after updating. A trigger in the database could have closed this gap, but it would also have run for any later change that removes transcript text, and could have deleted notes people want to keep.
- Unchanged quotes do not expire until a newer version runs its cleanup.

## Limits

A crash or power cut can lose the last few seconds of typing. A full backup must not be turned on for someone with notes until its list of deletions covers them.

This replaces "Nothing is saved to disk" in [`2026-12-22-meeting-notes-as-one-page.md`](2026-12-22-meeting-notes-as-one-page.md), and narrows [`2026-12-22-every-quit-asks-about-edited-meeting-notes.md`](2026-12-22-every-quit-asks-about-edited-meeting-notes.md) to notes that could not be saved.

See `MeetingNoteStore`, `MeetingNoteKeeper` and `Tests/RecallAppTests/SavedMeetingNotesTests.swift`.
