# A slow Codex gets more time

Recall runs the `codex` command to read and check its settings. Each run had five seconds. On a busy Mac a healthy Codex can take longer, and Recall then said it could not safely read the settings, although nothing was wrong with them.

Each run now has 30 seconds, and a whole check, connect or disconnect has 60. When time runs out, Recall says "Codex took too long to answer. Try again."

If Recall had already written the settings when Codex stopped answering, it puts the old content back, checks that it is back, and says so. If something else edited the settings meanwhile, or Recall can't put the old content back, it says that the configuration changed and that Codex may still have access. A disconnect that ran out of time never says access is gone.

**Cancel** ends the wait. Recall checks for that ten times a second, asks Codex to stop and puts the old settings back. The page then says that the change was stopped. If a connect finished just before, it stays and the page says so. The wait runs on its own queue, so it holds up neither the window nor the recorder.

Closing the window ends a check or a connect in the same way, also when the other AI Apps window is still open. A disconnect that was confirmed goes on, because otherwise Codex would keep access that the person just took away. If a change ends after **Cancel** or after the window closed, the page still says how it ended when it opens again, also after Screen Images was switched, until a **Check** gets a clear answer or a new change begins. Only a disconnect that worked isn't kept, because the entry could have been added again meanwhile. Recall doesn't keep it after a restart.

If a connect is stopped or put back, the page says to close existing Codex CLI sessions.

A file that isn't safe to read or change is still refused. If that happens while Recall puts the old content back, it says that the configuration changed.

See `CodexProfile` and `AIAppSetup`.
