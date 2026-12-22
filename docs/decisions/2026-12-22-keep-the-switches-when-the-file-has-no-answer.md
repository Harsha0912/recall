# Keep the switches when control.json has no answer

December 22, 2026

A pause ends only because someone ended it. Before this, a missing `control.json`, or one without `paused`, counted as recording with screen video on.

## What Recall does without an answer

- **While the app runs,** it remembers the last state it read from the file. If the file goes missing, or `paused` or `visualRecordEnabled` does, that state stays in effect, with the end time of a timed pause. The app then writes a complete file again, at its next half-second check.
- **At launch, after setup,** there is nothing to remember. Recall starts paused with screen video off. The menu says so once, and **Resume Recording** starts recording. It doesn't turn video on. Settings > Recording does.
- **On a first launch** nothing changes: paused until **Start recording**, with video on.
- **If the first pause can't be saved,** "Skip for now" tries again before it marks setup as done. If that fails too, setup stays open and says so. Capture can't start before then. "Skip for now" then always pauses, even if the pause was saved in the meantime and someone resumed from the menu while setup was open. Recall can't tell that from a file that never got the pause, so it takes the safe side.
- **After a file that can't be read,** Recall forgets what it remembered. If that file then goes missing, it stays paused.

`app-status.json` isn't used at launch. If someone paused while the app was closed, it would still say recording.

## How

- `RecordingState` marks a missing value as unknown. An unknown value counts as paused, or as video off, and is left out when the file is saved. So `recall call-mode on` can't answer for the pause. The HTTP API always sends both values.
- `LastRecordingState` holds the remembered state in memory. It exists only while something in this process observes the file, so a long-running `recall mcp` never brings back an old answer. Every read updates it.
- The repair goes through `RecordingControl.update`, needs the lock, and does nothing if the file has an answer by then. A pause that arrives at the same moment wins.
- If the whole data folder is gone, the app doesn't make it again.

## What it costs

- Until December 10, choosing "Skip for now" kept recording and wrote no file. Someone who built Recall from source before then and never changed a switch starts paused once.
- If a pause is saved and the file disappears before the app reads it, the app can't know about that pause. That takes both within about half a second.
- An older version of Recall still counts a missing value as recording.

## When a pause can't be saved

On a full disk, for example. The app used to show an error and keep recording. Now it stops recording at once, says that the pause isn't saved, and tries again at every half-second check.

- The pause is held in memory, in `LastRecordingState`. It ends when someone resumes in the app or through its API, or when a timed pause runs out. A "recording" value in the file doesn't end it, because the file can't show whether that value is old.
- `control.json` doesn't change while a pause is held, so `SavedPause` asks about a held pause before it uses the answer it remembers. The recorders are also told at once, as with a saved pause.
- `LastRecordingState` counts each time a held pause starts or ends. That count is part of the stamp a recorder compares before and after a read, so text read during a held pause is thrown away even if the pause ends before the read does. The half-second check compares it too, so it can't miss a resume that arrives while it's reading.
- Resuming works even if nothing can be saved, as long as the file already says what the person wants.
- A `recall` command can't hold a pause for the app. If `recall pause` can't save, it fails and says Recall may still be recording.
- **Limit:** if space frees up and someone runs `recall resume` before the app's next try, the app saves its pause over it. That is at most about half a second, and the menu shows the pause.
- If the app quits before it could save, the pause is lost. The menu says so beforehand.
- An update doesn't restart Recall while a pause isn't saved, not even with Update Now. The updater says what it's waiting for.
- Only a pause is held. Turning off call mode, screen video or recording Recall's own windows still shows an error if it can't be saved, and that switch stays on.

## What Recall says about it

- **Quitting can lose a pause that isn't saved,** so nothing suggests it without a warning. `recall status` can't see a held pause, and on a full disk the app can't report one. So it sends people to the Recall menu first, and says not to quit if the menu says "Pause Not Saved". The general problem alert does the same.
- **If the screen video choice is lost,** the menu, the menu bar tooltip, `recall resume` and `recall status` all say so until someone chooses. An unsaved pause comes first in the menu and tooltip. The commands leave the line out before Recall's first launch, and when `config.json` turns video off. Settings > Recording then has a **Keep Screen Video Off** button too, so nobody has to turn video on first to keep it off. While Recall records, the menu bar icon shows its warning mark. While it's paused, the icon keeps its pause bars, because being paused matters more.
- **The repair for a file that can't be read** is now just `{"paused": true}`. Writing screen video as off would look like someone's choice. Without it, Recall keeps video off and asks.
