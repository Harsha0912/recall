# Record Recall's own windows

Recall can record its search list, an opened memory, the timeline and most Settings pages, so someone can mark a range, show a problem in Recall and give an agent both the words and the pictures. The choice is Off, While Marking or Always. Off is the default, also after an update.

The risk is that a Recall window shows old history. A recording of it is a second copy of something the person may have hidden, excluded or deleted, or may hide or delete later.

What was chosen:

- Recall's process stays out of the capture filter. Only the one window that has just been checked is added, by window ID. A menu, dialog or approval is never added, and frames wait while one covers the window.
- A window is checked against the saved history it shows before any picture is kept, and again every 2 seconds. The check uses the saved text with its address, and the picture's saved list of apps. When one of these is missing, the window is left out. New content revokes the approval before it is drawn. Only showing the window again, followed by a new check, brings it back. A pause, a settings change or a Marking change never does.
- The saved text row and the check share one database transaction, so a delete cannot fall between them.
- Copies are ordinary rows under Recall's own bundle identifier. There is no new table, column, stored format or key. The choice is one optional value in `control.json`, written only when it is not Off.
- The link from a frame to its text row, which already exists, says which video belongs to a copy. A video of a Recall window links to its copy, and every other video links to other apps' text. Deleting copies removes only video with such a link, never by time, so another display's video and unsaved audio stay.
- Video of a Recall window is saved only while its text row exists. If the database is busy, that video is dropped instead of waiting, because a waiting file could not say what it belongs to.
- Copies do not record which memories they show, since that would need a new stored format. So deleting anything removes every copy made since the earliest deleted item, and any change to the hide or exclude rules hides earlier copies from AI apps when a hide rule is on. This removes more copies than strictly needed.
- A copy's text lives 7 days, or half the text limit when that is shorter. A window that shows text too close to expiry is left out, so a copy does not outlive the text it shows. The cleanup removes old copies only when it also finds expired text. It goes by age alone. An earlier version also removed copies made before the last settings change, in case a longer limit had applied, but that let an unrelated settings write delete recordings.
- A copy's video lives half the video limit, and a window that shows older video is left out, so a copied picture does not outlive the video it shows. Three gaps remain: shortening the text or video limit, cleanup that removes video early to save space, and an early cleanup when space is low, which deletes the expired video but leaves the copy to the next regular cleanup, normally within 6 hours.
- Copies show to AI apps only when they were saved after the current hide and exclude rules took effect. That goes by the order rows were saved, never by a date, so a clock change, an unrelated settings save or a restored settings file cannot show one again. Recall keeps a fingerprint of the rules, the range of rows saved under them and the ID of the last one in `own-windows.json`, beside `control.json`. It holds no history. Each new copy extends the range only if the file already names the copy before it, so an old file put back never covers a copy made under other rules. Any mismatch, a missing or damaged file, or a deleted last copy hides every copy. An earlier version compared the settings file's date with each copy's time, which failed when the clock was moved back.
- A window that shows something dated in the future is left out, since deleting that item would look for later copies only.
- When a Recall window closes or leaves a display, frames drawn just before can still arrive. For 2 seconds they count as part of its recording. Its video ends at most 2 seconds after the window was last seen on that display, however long the screen stays still, because deleting the recording deletes that video. Later frames that could still show it are dropped. Then one fresh picture is taken, so a still screen keeps a picture of its own.
- A display counts as crossed only when the window's straight path between two places Recall saw it touches that display. A display that is only inside the box around both places drops frames drawn before the move was seen, and is never counted.
- A copy is one row for at most a minute, so a window left open adds about one row a minute.
- A frame counts only when it was drawn while its window's contents were approved, not when it arrived. Each approval keeps its start and end, so a page that hasn't been checked is never saved under the page before it. A frame that arrives too late to be marked is dropped, for up to 10 seconds after the window moved.
- An opened memory and a timeline show one picture at a time, so only that picture must be proven, with the text listed around it. Checking the whole stretch left nearly every memory out, because one frame taken while an app was starting has no app list. While either is playing or loading a picture, it is left out.
- When text that was part of an open timeline disappears, that window is left out until it shows something else.

Left out for now: Replay, meeting windows, setup, Hidden Apps, Diagnostics and Remote MCP. Their content is live, private or not provable from saved history.

The tests use generated data.
