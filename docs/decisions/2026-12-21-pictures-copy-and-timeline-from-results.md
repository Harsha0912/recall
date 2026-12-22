# Pictures, copying and the Timeline from a search result

A result shows the saved frame its moment opens with. A speech result shows one only if there was a frame when the speech began. Pictures load for visible rows only, one at a time, at utility priority. At most 80 small pictures stay in memory. One goes when its row leaves the list, and closing the panel clears the rest. They use the same access check and frame checks as an opened moment. A picture that lives only on Google Drive is not downloaded, and a local-only screen is not shown. Both show the app icon instead.

Command-C copies the text of the selected results. Text highlighted in the search field wins, so what looks selected is what gets copied. Moving to a result, by arrow or click, or coming back from one, removes that highlight. Reopening a kept search highlights its words, ready to replace. A result that has been deleted since the search is not copied. Command-R shows a result in the Timeline with two minutes on each side, starting at that moment. That adds moments you did not choose, unlike a Timeline of selected results, so you can see what happened around one. Speech is listed even when its audio is no longer saved. Right-click and VoiceOver actions offer the same commands. Up and Down move between results while one is open, unless you are using its text or frame slider.

**Clicks and keys that arrive late**

- Old rows stay visible, and dim, while a new search runs. They ignore clicks until the new rows arrive.
- Arrow keys, Return and Command-R pressed during a search apply to its results. Typing again forgets them.
- Since December 22, neither is true for a list that belongs to earlier letters of the same words. See 2026-12-22-show-results-while-typing.md.
- For a quarter of a second after the list changes, for new moments or a new search, a click still hits the row that was under the pointer. If that row is gone, the click does nothing.
- The second half of a double-click is dropped when the first half changed the screen. It can't press a button on the next screen or answer the question about playing sound.

Clicking another app keeps the search for five minutes. Locking, sleeping, Escape and Command-W forget it.

**Recording Recall's own windows**

Search pictures are saved history, so each one keeps the saved frame it came from. The check that decides whether Quick Search may be recorded gets the frames of every row that is drawn, under the same rules as an opened memory. One picture of a hidden, excluded or deleted app, or one without a proven list of apps, leaves the whole window out. The recording stops before a picture appears and starts again only after a new check. Results are also left out while a picture is loading, and while older results stay on screen during a new search, unless they're for earlier letters of the same words. Those are checked like any finished list.

A Timeline opened around one result shows moments nobody chose, so the check gets all of them, not just the result. It's left out until they have been found.

So Quick Search with pictures is recorded only when they were saved with Steady Video Sampling on.

A speech result borrows the picture that was on screen when the words began. It never borrows one of Recall's own windows, because those recordings stay out of results unless you filter by Recall. While results are open, Recall checks twice a second that each picture's recording and its moment are still saved, and takes the picture away when they aren't.

Latest moments updates by itself. If a newer copy would replace the result you moved to, the list waits. It updates once you move to another result, and offers other new moments meanwhile. If that result was deleted, or new moments pushed the first one out of sight, Return, Command-C and Command-R do nothing for a quarter of a second, so a key press meant for it can't reach another result.

The Timeline around a result can include recordings of Recall's own windows from the two minutes on each side.
