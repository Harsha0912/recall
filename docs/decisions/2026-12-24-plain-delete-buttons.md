# Most buttons that delete are plain on macOS 26 and later

On macOS 26, a button marked as destructive in a question gets a red word on a red button. Measured on a made-up question with two buttons on macOS 26, in light and dark, normal, pressed and not in front:

| Button | Contrast of the word |
| --- | --- |
| Marked as destructive | 2.1 to 3.1 to 1 |
| The same, with the normal text color asked for | the same: macOS ignores the color |
| Plain | 8.6 to 12.7 to 1 |

4.5 to 1 is the usual minimum. So on macOS 26 and later, Recall no longer marks the risky button in its questions, such as Delete, Try Again, Turn Off or Allow on Next Launch. It looks like the other buttons. The question and the word on the button say what happens. This replaces "Delete is marked destructive so macOS draws it in red" from 2026-12-12 in `DECISIONS.md`. Versions after macOS 26 weren't measured. Older ones weren't either, and keep the red.

What made that change safe stays: Cancel or another safe button comes first, so Return never chooses the risky one. Apple's header says macOS may also guard a destructive button against accidental presses, without saying how. That guard, if there is one, is gone here.

One button keeps its red: **Turn Off, Delete Copies**, in the question about older recordings on Google Drive. It stands beside **Turn Off, Keep Copies**, and a wrong click there can delete recordings that exist nowhere else.

**Delete…** in the search window and **Stop and Revoke** for Remote MCP are drawn another way. They weren't measured and stay as they are.
