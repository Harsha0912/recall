# A reopened setup window keeps a pause

After macOS's Quit & Reopen, Recall comes back with "Recall is open again" and lists what is on and what is left. When setup was already finished, that window used to offer **Skip for now** and **Start recording**. Pressing Start recording ended a pause the person had set.

- When setup was finished before, the window has one button, **Done**. No way of closing it changes the pause.
- If Recall is paused, the window says so and points to Resume Recording in the Recall menu. Recording settings that can't be read count as paused, as everywhere else in the app.
- "Finished before" means a setup record exists. **Skip for now** saves one too, so someone who skipped setup and has saved something since sees **Done** and how to resume.
- Anyone who has never saved anything still gets **Start recording**, whether they skipped setup or started, saved nothing and paused. This uses the same check as **Finish Setup…** in the menu, with the same rare gaps listed in its note.
- Recall knows that only once its database is open, so the window can show **Done** for a moment first. **Start recording** then ignores clicks for about a second, so a click meant for Done can't start recording. Each click also checks again first, so it can't end a timed pause set a moment ago.
- When setup is unfinished, nothing changes. **Start recording** is still how recording begins the first time.

The welcome window and Settings also name the folder Recall runs from in the steps for **+**, such as `~/Applications`. The panel already did. A temporary copy still says Applications.

Not covered: setup can also open again because a permission went missing. That window still offers **Start recording**, as before.
