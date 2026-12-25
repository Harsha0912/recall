# Notice a display that appears while capture starts

Recall restarts all screen capture when macOS says that the displays changed. It starts to listen only after capture has started, so a display that appeared during the start got no video until the next message.

- Recall reads the active displays before it starts capture and once more right after it. It restarts if a display came or went, or its place, size or pixel count is different.
- If the displays can't be read after a start, Recall doesn't restart, because that could repeat forever.
- **Every message after that restarts capture,** also when the displays look the same. For a short time Recall compared them there too. But a display can go and come back before Recall handles the message. If macOS had ended its stream without saying so, nothing would restart it.
- **Cost:** macOS sends the same message when the brightness range of HDR video changes. Each change costs a few seconds of pictures.

Not tried with a real HDR screen or a dock. See `DisplayWatchTests`.
