# Say when a window is too long to read in full

December 22, 2026

Recall reads up to 50,000 characters or 4,000 parts of a window. Past that, some of the text isn't saved, and nothing said so.

- `recall status` and Settings > Diagnostics now show one line under Screen text while such a window is in front: "Window in front is too long to read in full, so some of its text may not be saved".
- The line never names the app or the window. It goes away with the next window that fits, and when recording is paused, stopped or not allowed.
- It says "may", because the parts past the limit can be empty.
- A window that ran out of its half second before reaching a limit isn't called too long, even if it is. Slow apps get no line yet.
- Nothing new is stored, and the menu's own status doesn't change.
