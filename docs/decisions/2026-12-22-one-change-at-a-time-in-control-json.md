# One change at a time in control.json

December 22, 2026

The app, the `recall` command and the server all change `control.json`. Each one read the file, changed one switch and wrote the whole file back. When two did that at the same moment, the second put the first one's old value back.

`RecordingControl.update` now holds `control.json.lock` while it reads, changes and saves. It writes the new file next to the old one, checks that the old one hasn't been replaced, then swaps them and reads the result. If something else got in between, it starts again from the new file.

**A later pause wins.** A resume can wait for the lock, or stall while holding it, and a pause can be saved in the meantime. So a change that records more is saved only if nobody has saved the file since that change was asked for. Otherwise it fails with a message and the file stays as it is. That covers resume, a shorter pause, call mode on, pictures on, recording more of Recall's own windows and a trial switch on. It fails even if the other change was to a different switch, because the file can't show that someone paused again while it was already paused. Any other change is applied again, so both are kept.

**When the lock is busy.** It waits a quarter of a second, because the menu calls it on the main thread. After that, a change that records more fails with a message, and any other change is saved without the lock. A lock file that can't be opened counts as busy. The system releases the lock when a process dies.

**Requests with two parts.** `POST /v1/control` saves the parts that stop something first, so a pause sent together with call mode on is saved even if call mode can't be turned on.

**Screen lock.** Locking the screen now always saves call mode off, even if it already looks off. That stops a "call mode on" that is still waiting.

**What people meant.** The menu's switches now save the opposite of what the menu showed. Before, they flipped whatever was in the file, so turning call mode off could turn it on if a screen lock had just done it. The pause shortcut leaves a longer pause it hadn't seen yet as it is, instead of replacing it with an hour. If the welcome window can't start recording, it says so and stays open.

**Older versions** don't know about the lock. One running beside this version can still overwrite a change if it read the file before the change and saves after. This version notices when an older one gets in the middle of its own change, but can't stop the older one. A process that freezes between its last check and the swap can do the same.

**Lock order.** Nothing else is locked while this lock is held. `config.json.lock` is released before `control.json` changes, and the updater takes its own locks first.
