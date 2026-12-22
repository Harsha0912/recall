# Say so when recording goes quiet

December 22, 2026

If saving waited behind a long database read, the screen text loop could not look at the screen either. The menu still said "Recording", because nothing checked how long ago the last look was. One recorder that did not answer also held back the status lines of all the others, so they kept their last good text.

- `QuietWatch` checks every 10 seconds on its own dispatch queue. It does not use Swift's shared threads, the database or the main thread, because those are what gets stuck.
- **Looking and saving:** the screen text loop reports after every look. No report for 60 seconds, or three capture intervals if that is longer, counts as a stop. It reports for an unchanged screen, an excluded app, a pause and a missing permission too, so none of those count.
- **Recorders:** a request for their status lines with no answer for 60 seconds counts.
- **Pictures:** only while the recorder says it is recording, so not when video is off, or stopped for low space or a reason the status already gives. None for 3 minutes, while saved screen text changed in at least 3 checks. A still screen sends no pictures either, so time alone is not enough. Three minutes leaves room for the recorder to come back by itself.
- **Sound needs nothing new.** The microphone line already says so after 10 seconds without input, and the system audio line after 30. If a recorder is too stuck to say it, the check above notices.
- The wait starts again after a lock, a display sleep or a check that was itself held up. The clock stops while the Mac sleeps.
- Nothing is shown while paused, locked or asleep.
- The menu, its icon, Diagnostics, `recall status` and the note for AI apps all say it. There is no new window, sound, notification or status field: `app-status.json` uses its existing `message`.
- It only says so. It never restarts anything.
- `recall status` used to call an app "not running" when its status was two minutes old. If that process is still the same app, it now says "open but not answering".

- The check for old database copies ran on the main thread every 30 seconds, and it waits for the same database. A long read froze the menu too, so the notice could not appear. It now runs off the main thread. While a local test update is on offer, that check and the schema version in the status still use the main thread.
- While a notice shows, the status file is written every 30 seconds, so it does not look like a closed app.

What it does not notice: pictures that arrive but are never kept, and a stuck recorder while the display is asleep. If the main thread is stuck for another reason, the menu cannot change, and only `recall status` and the note for AI apps can say so. After recording comes back the notice goes away, and nothing marks the gap.
