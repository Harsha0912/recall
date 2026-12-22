# Say so when recording goes quiet

December 22, 2026

If saving waited behind a long database read, the screen text loop could not look at the screen either. The menu still said "Recording", because nothing checked how long ago the last look was. One recorder that did not answer also held back the status lines of all the others, so they kept their last good text.

- `QuietWatch` checks every 10 seconds on its own dispatch queue. It does not use Swift's shared threads, the database or the main thread, because those are what gets stuck.
- **Looking and saving:** the screen text loop reports after every look. No report for 60 seconds, or three capture intervals if that is longer, counts as a stop. It reports for an unchanged screen, an excluded app, a pause and a missing permission too, so none of those count.
- **Recall's own recorder list:** a request for the status lines with no answer for 60 seconds counts. One stuck recorder does not cause that, because each has 2 seconds to answer and is then shown as "not answering". This is for when the list itself, or all of Swift's shared threads, are stuck.
- **Pictures:** only while the recorder says it is recording, so not when video is off, or stopped for low space or a reason the status already gives. None for 3 minutes, while saved screen text changed in at least 3 checks. A still screen sends no pictures either, so time alone is not enough. Three minutes leaves room for the recorder to come back by itself.
- **Sound needs nothing new.** The microphone line already says so after 10 seconds without input, and the system audio line after 30. A recorder too stuck to say it is shown as "not answering".
- The wait starts again after a lock, a display sleep or a check that was itself held up. The clock stops while the Mac sleeps.
- Pausing, locking or sleep clears a notice at once, so an old one never comes back on resume.
- Nothing is shown while paused, locked or asleep, or while Recall is trying a failed screen text start again. That already shows its own error. A start that hangs counts after 60 seconds, because nothing is looking at the screen.
- The menu, its icon, the Status page in Settings, `recall status` and the note for AI apps all say it, except when the very first look after opening hangs. Then only the menu, its icon and the Status page do. The status stays plain "starting", because the updater reads a message there as an unfinished start. There is no new window, sound, notification or status field: `app-status.json` uses its existing `message`.
- While it shows, the "Switches" line of `recall status` says "not paused" instead of "recording", so the two never disagree.
- It only says so. It never restarts anything.
- When the status is over two minutes old and the same app is still open, `recall status` says "open but not answering". It keeps the plainer "not reporting" if Recall last said it was paused or had an error, because it can stop writing its status then without being stuck.

- The check for old database copies ran on the main thread every 30 seconds, and it waits for the same database. A long read froze the menu too, so the notice could not appear. It now runs off the main thread. Test builds with an update channel also read the schema version on every status write. That is now remembered and read again with the same check, so it can be about 30 seconds old. That is safe: it only changes if a newer Recall upgrades the same database while this one is open, and an older build refuses a newer database before changing anything. While a local test update is on offer, the check for old copies still uses the main thread.
- While a notice shows, the status file is written every 30 seconds, so it does not look like a closed app.

What it does not notice: pictures that arrive but are never kept, a stuck recorder while the display is asleep, and a screen recorder that hangs while starting. That last one shows as "Visual record: stopped" and "Recording Limited", as before.

It could be wrong about pictures if an app keeps changing text that is not visible while the screen itself stays still. During a pictures notice, the "Subsystems" line of `recall status` can still say "video recording", because the recorder is running. A very large delete can also hold the database for over a minute, and then the notice shows until it is done. If the main thread is stuck for another reason, the menu cannot change, and only `recall status` and the note for AI apps can say so. After recording comes back the notice goes away, and nothing marks the gap.
