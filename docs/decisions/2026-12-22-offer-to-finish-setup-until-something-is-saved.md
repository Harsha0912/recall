# Offer to finish setup until something is saved

Closing the welcome window counts as Skip. On a new Mac that left Recall paused with no end, and the menu said only "Paused".

While Recall is paused with no end and its library has never saved anything, with no older history beside it, the menu now says that setup isn't finished and offers **Finish Setup…**. Opening Recall again shows the welcome window instead of search, once per launch, unless **Finish Setup…** already showed it. After that it opens search as usual, as "Open search in one native panel" (2026-12-12) describes. Recording never starts by itself.

Nothing new is stored. "Never saved anything" means that there are no screen moments, transcripts, sound, video or pins, and that `embedding_queue` has never counted a deleted moment or transcript. So someone who deletes their whole history isn't sent back to setup. A few emptied libraries still count as new: one that only ever held video, pins or sound with no words, and one emptied before layout version 5, which added that count.

If `recall.db` goes missing, a new one begins, and it has never saved anything. So Recall also looks for an older history, and makes the offer only after that search has found nothing. There is no offer while the search runs or when it can't tell. It looks again after a delete or a cleanup, which can be six hours later, and when Recall opens again. Once Recall has found something, it makes no offer for as long as it stays open, even if that is deleted.

| Place | What it means |
|---|---|
| A finished recording in `media` or `coverage`, listed nowhere | A history. It can be older, or sound that still waits for its entry |
| Any other file there from before this library | A history |
| A copy of `recall.db` from before an upgrade, older than this library | A history. A newer copy doesn't count, because an unused library can be upgraded too |
| Another file with `.db` in its name, `google-drive-on`, `google-drive-forget`, `google-drive-kept`, `media-lost.log` or `discarded-video` | Can't tell. Recordings may be on Google Drive only, or something was recorded once |
| `full-backup.json`, `full-backup-left`, `full-backup-source.json` or `restore-unfinished.json` | Can't tell. A history may be in a full backup, or a restore was cut short |
| A link inside `media`, or a folder that can't be read or goes away | Can't tell |
| The other default folder, `~/Recall` or `~/Library/Application Support/Recall`: a file that starts with `recall.db`, or a finished recording | A history. A code checkout at `~/Recall` doesn't count |
| The other default folder: another file with `.db` in its name, one of the traces above, or when that folder, its `media` or its `coverage` is a link | Can't tell |

Not covered, so these still count as new: a lost library that held only text and left no copy, one whose older files were all deleted before Recall opened again, a `recall.db` that someone moved into a subfolder, and a history in a folder someone chose with `RECALL_DATA_DIR` before. Recall doesn't ask Google Drive or the Keychain for this.

Until a restore from Google Drive has put a history in place, Recall hasn't opened a library, so there is no offer. After a restore there is none either: the restored library has saved something, or `full-backup-source.json` shows where it came from. If a restore was cut short while it put the history in place, its files stay and the answer is "can't tell". If it stopped before that, no history was restored, and someone who starts a new history instead counts as new. This is only about **Finish Setup…** and the window after Quit & Reopen: the first welcome window keeps its own **Start recording**. The window from **Finish Setup…** doesn't offer a restore, because Recall has already opened a library by then.

Someone new who turns on **Back Up Everything** before the first recording gets no offer after the next search, because `full-backup.json` can't be told from an older one. **Resume Recording** still works.

Choosing Delete Recent in a library that never saved anything can leave `recall.db-purge-pending` for a moment. Then the offer can be gone until the next search.

If the other default folder is a link, this search doesn't follow it. A link could lead to a folder or drive that macOS asks about, or to a drive that is asleep. The check that chooses the data folder can still look for `recall.db` behind that link, as before. For `~/Recall` it does so only while the new folder has no `recall.db`.

Someone who chose **Skip for now** on purpose sees the offer too, until the first thing is saved.

If Recall can't read whether its library has ever saved anything, there is no offer until it opens again.
