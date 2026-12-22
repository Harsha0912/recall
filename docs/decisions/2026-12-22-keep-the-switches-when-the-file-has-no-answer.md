# Keep the switches when control.json has no answer

December 22, 2026

A pause ends only because someone ended it. Before this, a missing `control.json`, or one without `paused`, counted as recording with screen video on.

## What Recall does without an answer

- **While the app runs,** it remembers the last state it read from the file. If the file goes missing, or `paused` or `visualRecordEnabled` does, that state stays in effect, with the end time of a timed pause. The app then writes a complete file again, at its next half-second check.
- **At launch, after setup,** there is nothing to remember. Recall starts paused with screen video off. The menu says so once, and **Resume Recording** starts recording. It doesn't turn video on. Settings > Recording does.
- **On a first launch** nothing changes: paused until **Start recording**, with video on.
- **If the first pause can't be saved,** "Skip for now" tries again before it marks setup as done. If that fails too, setup stays open and says so. Capture can't start before then.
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
