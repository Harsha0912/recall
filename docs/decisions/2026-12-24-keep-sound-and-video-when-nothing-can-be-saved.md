# Keep sound and video when nothing can be saved

When the entry of a finished recording can't be saved because the database is busy, Recall keeps the file with a small note beside it, and a later cleanup adds the entry. For every other error it deleted the file. So after a damaged page had made the connection useless, each finished sound and video file was deleted, and nothing counted it as lost.

Now a file is also kept, with the same note, when nothing can be saved or read on the connection any more. The next opening adds it. There is no new kind of note or stored field.

A busy database, a full disk and a database that only refuses writes behave as before. Video that shows Recall's own windows is still dropped, because the note can't say which pages it shows. That isn't counted as lost. Local-only video is still dropped too, and counted as lost. So is the sound of a call that Recall started to record by itself, which isn't counted.

## Only what belongs to a saved page

Without a saved page, Recall can't tell which app a picture or speech belongs to, so a hide rule might not cover it.

So Recall remembers in memory when it last looked at the screen, and each stretch in which a look failed or page growth wasn't saved. Before Recall writes the note, it keeps only what comes before the first stretch that touches the file. While screen text is on, it also keeps nothing after the last look:

- **Pictures** from later get no entry, so nothing finds them. The video file itself still holds them, as it does for pictures that a hide rule covers.
- **Sound** is cut at that moment.
- **If nothing is left,** or less than a second of sound, the file is deleted and counted as lost.

After a failed look, such a stretch ends only when a look finds a page that is saved. An excluded app, Recall's own window or a pause isn't enough, because the lost page can still be visible behind it or come back. If Recall forgets page growth, for example after a delete, the time from its last save to that moment counts as unsaved.

When screen text starts or goes on after a pause, what is recorded then counts as unsaved until the first look. If it can't start at all, that stays so.

A page that grew counts only as far as it was saved. Recall can wait 30 seconds before it saves such growth, so up to a minute more can be cut. An app that shows neither text nor a title, and a screen that Recall can't read, don't count as a look. So the whole file that is being recorded can go: usually up to 5 minutes of video for each display, and one clip for each kind of sound. A video is only saved when the next picture comes, so for a screen that doesn't change it can cover hours. While screen text is off on purpose, or the display sleeps, there are no new pages to protect. A sound file that begins and ends then is kept whole, unless a failed look came before and no saved page was seen since.

Recording [stops within seconds](2026-12-24-stop-when-nothing-can-be-saved.md), so usually only the last seconds go. A cut end isn't counted as lost, but a meeting is told that its sound is incomplete. Recall's window says that the last few minutes may be missing.

The times come from the Mac's clock. If the clock changes in those few seconds, the cut can be off, and too much can stay or go.

## Adding it at the next opening

If the damaged page is one that this file needs, adding it would make the new connection useless too, and Recall would stop recording after every opening. So it tries each file on a second connection first and takes that back. Asking the Keychain for the key again could bring up a question from macOS, so Recall keeps the key in memory while the history is open, masked with random bytes that are kept beside it. That hides it from a plain look through the memory, not from someone who can read all of it and knows how it's masked. If that fails, for any reason, the file waits for the next cleanup or opening. Damage in the lists of sound and video, which cleanup reads anyway, still stops recording.

## What still removes a kept file

- **A pause** deletes the last minute of speech that waits for its words, including kept files. That works from the notes and doesn't need the database. It also works after recording has stopped by itself.
- **A delete** removes kept files from the chosen time. `recall delete` does it on its own connection.
- **A delete that fails because of damage** removes them too, one by one. So does `recall delete` when it can't open the history, for whatever reason. The rows stay until the delete is tried again, and Recall says that it failed. After other errors on an open history, the files stay for the next try, as before. If the history file is missing or empty, `recall delete` says that nothing was deleted, and they stay too.

A video that ends while `recall delete` waits for the app is [dropped, not kept](2026-12-23-video-checks-a-waiting-delete.md).

If a delete fails and the note of a file can't be read, the file goes when the file was written up to 10 minutes after the chosen time.

## Limits

- **Meeting notes can still show some speech from beside a hidden app,** with or without damage.
- Screen text from that time is lost. Nothing keeps it.
- Files that can't be added wait until the history is repaired. The time and storage limits don't remove them while they wait.
- If someone puts back an older `recall.db` or starts a new one, waiting files are added to that one. Files that waited for a busy database already were.
- If Recall quits before a confirmed delete has failed, the kept files stay, like everything else the delete should have removed.
- `recall audio record` doesn't look at the screen, so its sound is kept whole.
- A failed delete of a time that a kept file only partly covers removes the whole file.
- A file that macOS has locked can't be removed. Its note goes, so it's never added, and cleanup deletes the file once it's unlocked.
