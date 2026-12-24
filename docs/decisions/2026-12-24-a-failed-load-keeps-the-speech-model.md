# A failed load keeps the speech model on disk

FluidAudio's usual load deletes a model part that doesn't load and downloads it again. That is right for a damaged file. But a load can also fail for a moment, for example when memory is short. Without internet, Recall then had no speech model until the Mac was online again.

## What we chose

- **If the whole model is on this Mac, Recall loads it with `AsrModels.loadLocal`,** which never deletes or downloads anything. It opens Recall's parts with the same settings. If another app put a `CtcHead` part into the shared folder, it opens that too, and a broken one makes the load fail. A new copy doesn't help then, and Recall downloads one each time it reopens and fails three times. FluidAudio only ships that part with another model.
- **After a failed load, the clip keeps waiting.** While it records, Recall tries again after 1, 2, 4, 8 and then every 10 minutes. The next speech tries too, at most once a minute.
- **After three failed loads in a row, Recall treats the files as damaged.** Core ML's errors don't say whether a file is damaged or the Mac is short of memory, so Recall counts instead. `recall transcribe` ends right after a failure, so it loads twice and then does the same.
- **A new copy comes first, the old one goes last.** Recall downloads into its own folder next to the model and loads the copy there, vocabulary included. Only then does each of Recall's own parts change places with the new one. FluidAudio's folder is shared, so parts that only other apps use stay.
- **A repair that didn't finish goes on later.** A stopped download continues where it stopped, however long that takes. A whole copy that didn't load is checked again without another download. If it still doesn't load a day later, it is thrown away and downloaded again. A Mac that can never load the model therefore downloads up to one copy a day while Recall records.
- **If a new copy is in place and still doesn't load, there is no other one** until the model has loaded or Recall reopens.
- **It needs 2 GB of free space.** A copy takes about 0.5 GB for a while, and the rest stays free for the sound and text that Recall is saving. What is already downloaded counts. With less, the clips wait. Close to 5 GB free, a download can stop screen video a little sooner than usual. That is better than speech without words.
- **The app says so.** While clips wait, the menu shows "Recording Limited", and Settings → Status shows the reason and how many clips are pending.
- **One Recall repairs at a time.** A file lock keeps the app and the command apart.

## What stays the same

- If a part is missing or a download was left unfinished, FluidAudio downloads what is missing straight into the model's folder. Recall then loads the model, even if a leftover `.partial` file is still there. As before, this needs internet.
- The speaker models and the speech check still use FluidAudio's own load. Losing those costs speaker labels or the finer check, never words.
- A damaged file that still loads is not noticed.
- While a new copy downloads, clips wait, as they do for the first download.

## Where to look

- `Sources/RecallAudio/Engines/ModelHolder.swift` (when to load, repair and wait)
- `Sources/RecallAudio/Engines/ModelRepair.swift` (the new copy)
- `Tests/RecallAudioTests/ModelHolderTests.swift`, `Tests/RecallAudioTests/ModelRepairTests.swift`
