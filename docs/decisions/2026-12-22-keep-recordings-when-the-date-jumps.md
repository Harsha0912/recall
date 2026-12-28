# Keep old recordings when the Mac's date jumps

Cleanup compares each recording's date with the Mac's clock. When the clock is suddenly far ahead, old recordings look too old before they are. A Mac that was switched off for that long looks exactly the same, so Recall can't tell which it is. It can only wait, or ask.

## What we chose

Recall keeps the date it expects. While it runs, it measures how much time really passes with a clock that the date setting doesn't change and that also counts sleep. So sleep is never mistaken for a jump, and small steps of more than an hour add up. When the date is later than expected:

| Later by | What Recall does |
|---|---|
| up to 2 days | cleans up as before |
| more than 2 days | keeps everything for a day, then cleans up |
| more than 7 days | keeps everything until someone answers |

- **It asks after 3 days, not 7, if any limit is under 14 days.** Smaller Macs keep 7 days of video.
- **The question** is one line in the menu, "Old Recordings Kept: Check the Date…", and a note in Settings > Storage that counts what would go. "Date Is Right, Delete Old Recordings" cleans up at once. "Keep Everything for Now" hides the menu line. The line comes back if the date jumps again or Recall restarts, because the choice isn't saved.
- **An answer counts only for the jump it was asked about.**
- **The wait ends by itself** when the date is back to what Recall expects.
- **The last 10 minutes of a wait** always pass with the Mac awake and Recall open, so a date that's wrong on waking can still be put right. A gap of more than 5 minutes between two checks doesn't count towards them.
- **After more than 2 days asleep,** the cleanup waits 10 minutes, so a date that's wrong on waking can be put right first. It asks nothing.
- **An earlier date is believed at once,** because it can only keep more. So putting the date right works in every state, also after a wrong date was believed, and any later jump counts in full. The date has to be right when Recall checks it. If it's right only for the moments between opening and the first check, Recall doesn't notice. The price: a clock that's far behind for a minute at startup leads to one question once it's right.

## What waits

Everything Recall deletes by date or for space: the age limits, the storage limit, database copies from before an upgrade, and moving old files to Google Drive. `recall retention run` waits too, and says why. The app has to be open for the wait to end.

- **Leftover files are still cleared** during the wait, such as those a delete couldn't remove. Files from around the jump stay, because one of them may still be in use. That includes decrypted copies made for playing, and the clearing at launch.
- **Delete Recent and `recall delete` don't wait.** They never look at the saved date.
- **On a disk that's nearly full,** the first cleanup after the wait still deletes no more for space than Recall added since the last one.
- **If a folder can't be read,** for example on a drive that isn't connected, recordings from an earlier history in it can't be counted. The number in Settings can then be too low. If the database and the saved dates are gone too, and the date is wrong, Recall can't notice the jump from them.

## The saved file

`cleanup-dates.json` holds the date Recall expects and, when the Mac's date is more than an hour later, the date the Mac showed at that moment. Nothing else is saved. During a one-day wait both dates are the ones from its start, so after a restart Recall still knows how long it has waited.

Recall checks and saves the date 10 minutes after it opens, then once an hour. While it waits it checks every minute, and saves less often. After a restart, also one for a macOS update, it can't measure how long it was closed, so that time counts as a jump. A gap of up to 2 days is normal, and counts as waiting, also if the date is wrong by that much. A longer one is added to what the date is already ahead, also during a wait. So a wrong date by more than 2 days after a real weekend off can't pass as time that was waited.

- **Missing or damaged,** or more than 2 days ahead of the clock: Recall starts from the newest recording from before it was opened, also one from an earlier history that this database doesn't list. For those it uses the start of the recording, because a file copied without its dates only tells the day. After a restore they count only if the database lists nothing.
- **From a newer version:** it reads the fields it knows.
- **Can't be saved:** it waits in memory and tries again. If Recall also restarts and has already recorded under the wrong date, it can't notice the jump any more.
- **An older Recall ran in between:** the expected date is old, so there may be one wait too many.

## What this costs

- After more than 2 days with the Mac switched off, or Recall closed, recordings past their limit stay up to a day longer. After more than a week they stay until someone answers.
- While it waits, Recall can grow past its storage limit. Video still stops below 5 GB free.
- If the clock was behind by more than a week, or wrong for days with the Mac switched off in between, Recall asks once after it's right.
- After a restart, time already waited counts as time switched off. With a limit under 14 days, a weekend off, a day of use and one more day off can then lead to the question. Nothing is deleted until it's answered.
- If Recall is never open for more than 10 minutes at a time and is closed in between, a one-day wait never ends, and Recall doesn't ask. Nothing is deleted.
- A Mac that's regularly off for more than 2 days is asked now and then, because those gaps add up until a wait ends. One that's switched on for a few hours once a week is asked about every other week. With a limit under 14 days, it's asked each time. We first let that Mac clean up without asking, but then one wrong date could delete a week of recordings early.
- If the Mac's own clock goes wrong while it hibernates, macOS may report that as sleep. Recall then waits only 10 minutes.

## What it doesn't cover

- Recordings made while the clock was far behind keep their old dates. Once the clock is right, they can look past their limit and be deleted, without a wait or a question.
- A date that goes wrong by up to 2 days while Recall is closed looks like normal time off, so Recall believes it. During a one-day wait it even counts as waiting. Cleanup can then run up to a day early, with a date up to 2 days further ahead than the rule allows. That counts each time Recall is closed, so it can add up if the date goes wrong again each time.
- The storage limit spares the last 24 hours by the Mac's clock. If that is a day or two ahead, newer recordings can go too.

`DateRuleTests.swift` puts the date right from every state and then lets it jump again. It also runs 160 random series of jumps, gaps and restarts, always the same ones, against the rule in the table. They leave out only the case above with Recall closed.

Tests are in `ClockJumpGuardTests.swift`, `DateRuleTests.swift`, `DateJumpMenuTests.swift` and `StorageLimitKeepsHistoryTests.swift`, all with made-up history.
