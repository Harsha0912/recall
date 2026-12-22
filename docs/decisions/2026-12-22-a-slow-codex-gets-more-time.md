# A slow Codex gets more time

Recall runs the `codex` command to read and check its settings. Each run had five seconds. On a busy Mac a healthy Codex can take longer, and Recall then said it could not safely read the settings, although nothing was wrong with them.

Each run now has 30 seconds, and a whole check, connect or disconnect has 60. When time runs out, Recall says "Codex took too long to answer. Try again."

If Recall had already written the settings when Codex stopped answering, it puts the old file back, checks that it is back, and says the settings weren't changed. If something else edited the settings meanwhile, Recall keeps that edit and says the configuration changed, as before. A disconnect that ran out of time never says access is gone.

**Cancel** and closing the window end the wait. Recall checks for that ten times a second, asks Codex to stop and puts the old settings back. If they were edited meanwhile, or a connect had already finished, the page still shows that when it opens again, until a **Check** gets a clear answer. The wait runs on its own queue, so it holds up neither the window nor the recorder.

A file that isn't safe to read or change is still refused, with the same message as before.

See `CodexProfile` and `AIAppSetup`.
