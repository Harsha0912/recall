# Keep old recordings when the Mac's date jumps

Cleanup compares each recording's date with the Mac's clock. If the clock is far ahead, everything looks too old, and putting the clock right doesn't bring it back. On made-up history, one cleanup with the clock 31 days ahead deleted all video and sound, and 91 days ahead deleted all text and pins too.

A Mac that was really off for months looks exactly the same at that moment. So Recall can't tell which it is. It can only wait, or ask.

## What we chose

Recall saves the last date it saw at a cleanup. When the date is later than expected:

| Later by | What Recall does |
|---|---|
| up to 2 days | cleans up as before |
| more than 2 days | keeps everything for a day, then cleans up |
| more than 7 days | keeps everything until someone answers |

- **It asks after 3 days, not 7, if any limit is under 14 days.** Smaller Macs keep 7 days of video.
- **It also asks before a pin would go.**
- **The question** is one line in the menu, "Old Recordings Kept: Check the Date…", and a note in Settings > Storage that counts what would be deleted. "Date Is Right, Delete Old Recordings" cleans up at once. "Keep Everything for Now" hides the menu line. The line comes back if the date jumps again or Recall restarts, because the choice isn't saved.
- **The wait ends by itself** when the date is back to about where it should be, also after days with a wrong date and after a restart.

## What waits

Everything Recall deletes by date or for space: the age limits, the storage limit, database copies from before an upgrade, and moving old files to Google Drive. `recall retention run` waits too, and says why.

- **Leftover files are still cleared** during the wait, such as those a delete couldn't remove. Files from around the jump stay, because one of them may still be in use. That includes decrypted copies made for playing.
- **Delete Recent and `recall delete` don't wait.** They never look at the saved date.
- **On a disk that's nearly full,** the first cleanup after the wait still deletes no more for space than Recall added since the last one.

## The saved file

`cleanup-dates.json` holds the last date seen and, while waiting, when the wait began. While Recall waits, the last date seen moves on with the time that passes. That's how it knows the right date again after a week with a wrong one.

Whatever is wrong with the file, Recall keeps more, not less:

- **Missing or damaged,** or dated in the future: it starts from the newest recording up to now.
- **From a newer version:** it reads the fields it knows.
- **Can't be saved:** it waits in memory and tries again. After a restart the old date is still there, or the newest recording.
- **An older Recall ran in between:** the date is old, so there's one wait too many.

## What this costs, and what it doesn't cover

- After more than 2 days away, recordings past their limit stay up to a day longer. After more than a week they stay until someone answers.
- While it waits, Recall can grow past its storage limit. Video still stops below 5 GB free.
- A clock that's 2 to 7 days ahead for more than a day still deletes things up to 7 days early. Up to 2 days ahead isn't noticed.
- If the file is missing and Recall has already recorded under the wrong date, nothing shows that the date is odd.
- Recordings made while the clock was behind still look old once it's right.

Tests are in `ClockJumpGuardTests.swift`, `DateJumpMenuTests.swift` and `StorageLimitKeepsHistoryTests.swift`, all with made-up history.
