# A reopened setup window keeps a pause

After macOS's Quit & Reopen, Recall comes back with "Recall is open again" and lists what is on and what is left. When setup was already finished, that window used to offer **Skip for now** and **Start recording**. Pressing Start recording ended a pause the person had set.

- When setup was finished before, the window has one button, **Done**. No way of closing it changes the pause.
- If Recall is paused, the window says so and points to Resume Recording in the Recall menu. Recording settings that can't be read count as paused, as everywhere else in the app.
- "Finished before" means a setup record exists. **Skip for now** saves one too, so someone who skipped setup and has saved something since sees **Done** and how to resume.
- Anyone who has never saved anything and has no older history still gets **Start recording**, whether they skipped setup or started, saved nothing and paused. The exception is a first recording that was lost or thrown away and left a trace, such as `media-lost.log` or `discarded-video`. Then Recall can't tell and shows **Done**. This uses the same check as **Finish Setup…** in the menu, with the same rare gaps listed in its note.
- Recall knows that only once its database is open and its search for an older history has found nothing, so the window can show **Done** for a moment first. **Start recording** then ignores clicks for at least a second, so a click meant for Done can't start recording. Each click also checks again first, so it can't end a timed pause set a moment ago.
- When setup is unfinished, nothing changes. **Start recording** is still how recording begins the first time.

The welcome window and Settings also name the folder Recall runs from in the steps for **+**, such as `~/Applications`. The panel already did. A temporary copy still says Applications.

The window from **Finish Setup…** follows the same rule. If something has been saved or a timed pause chosen while it was open, it shows **Done** and keeps the pause.

Not covered: the very first welcome window still offers **Start recording** if it stays open while recording is resumed and paused from the menu. Setup can also open again because a permission went missing. That window still offers **Start recording**, as before.
