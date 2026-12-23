# Restart capture only when the displays differ

macOS sends the same message for a new display, another arrangement or resolution, and for changes that don't concern Recall, such as the brightness range of HDR video. Recall restarted all screen capture at each one, which costs a few seconds of pictures.

- Recall reads the active displays before it starts capture. At each message it reads them again and restarts only if a display came or went, or its place, size or pixel count is different, or if a display isn't being recorded at the place where it is now.
- Recall starts to listen only after capture has started. So it compares once more right after that, and a display that appeared in between isn't missed until the next change.
- If the displays can't be read at a message, Recall restarts, as before. After a start it doesn't, because that could repeat forever.
- A stream that macOS stops still restarts on its own.

Not tried with a real HDR screen or a dock. See `DisplayWatchTests`.
