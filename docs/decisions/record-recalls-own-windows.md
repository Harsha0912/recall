# Record Recall's own windows

Recall can record its search list, an opened memory, the timeline and most Settings pages, so someone can mark a range, show a problem in Recall and give an agent both the words and the pictures. The choice is Off, While Marking or Always. Off is the default, also after an update.

The risk is that a Recall window shows old history. A recording of it is a second copy of something the person may have hidden, excluded or deleted, or may hide or delete later.

What was chosen:

- Recall's process stays out of the capture filter. Only the one window that has just been checked is added, by window ID. A menu, dialog or approval is never added, and frames wait while one covers the window.
- A window is checked against the saved history it shows before any picture is kept, and again every 2 seconds. When the answer is unclear, the window is left out. New content revokes the approval before it is drawn.
- The saved text row and the check share one database transaction, so a delete cannot fall between them.
- Copies are ordinary rows under Recall's own bundle identifier. There is no new table, column, stored format or key. The choice is one optional value in `control.json`, written only when it is not Off.
- The link from a frame to its text row, which already exists, says which video belongs to a copy. A video of a Recall window links to its copy, and every other video links to other apps' text. Deleting copies removes only video with such a link, never by time, so another display's video and unsaved audio stay.
- Video of a Recall window is saved only while its text row exists. If the database is busy, that video is dropped instead of waiting, because a waiting file could not say what it belongs to.
- Copies do not record which memories they show, since that would need a new stored format. So deleting anything removes every copy made since the earliest deleted item, and any change to the settings file hides earlier copies from AI apps when a hide rule is on. This removes more copies than strictly needed.
- A copy lives 7 days, or half the text limit when that is shorter. A window that shows text too close to expiry is left out, so a copy does not outlive the text it shows.

Left out for now: Replay, meeting windows, setup, Hidden Apps, Diagnostics and Remote MCP. Their content is live, private or not provable from saved history.

The tests use generated data.
