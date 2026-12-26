# Screen capture is not another caller

December 23, 2026

Recall checks about once a second that a call is still the only one using the microphone. If any program it doesn't know has a sound input open, the call is unclear, and the recording of the app's sound ends.

macOS records sound for apps in its own program, `/usr/libexec/replayd`. While it does, it has a sound input open itself. Recall counted that as a possible second caller, so its own recording ended the call's sound after about a second. This was measured in two of two made-up Teams calls on macOS 26.2. While only the screen was recorded, `replayd` had no input open.

Now that one program doesn't count, in either direction. Recall knows it by where it runs from, not by its name. That folder is on the sealed system volume, so another app can't put its own program there. Every other unknown program with an open input still makes a call unclear, including macOS's own calling service.

It never counts, not only while Recall records. Its input can still show for a moment after Recall stops, and sharing a screen with sound may open it too.

## Limits

- `replayd` works for every app that records the screen or its sound. Recall can't tell which app it is working for. If another app took its microphone for a call through `replayd`, Recall wouldn't see that second caller. It would still record only the app the person accepted.
- Other macOS helpers can open the microphone during a call, such as Siri, Dictation or Live Captions. They still make a call unclear.

The tests use made-up lists of programs. Real calls weren't tried.
