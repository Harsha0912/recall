# Carry on when one clip can't be transcribed

Waiting clips are transcribed oldest first. When one failed, the rest stayed without words until something else started them again, and a clip that always failed was first in line every time, also after a restart.

## What we chose

- A clip that fails is set aside in memory, and the next one is tried. Its sound stays saved. Problems with the speech model still stop the whole line, as before.
- After 3 failures in a row the round ends, because the cause is probably not the clips.
- Clips set aside are tried again on the retry timer while recording, at growing intervals, and once when transcription works again. They aren't tried for every new clip.
- A sound file that can't be read is tried again the same way. It used to wait for the next launch. The clip after it doesn't wait.
- The clip right after one that was set aside waits too, because its words are matched with the ones before it. The wait ends after 3 tries that count. A try counts only when another clip got through, so an outage doesn't use them up.

There is no new table, column or stored format. Saved lines are never rewritten. A restart starts over.

`recall transcribe --pending` has no timer, so it still ends after 3 failures in a row.
