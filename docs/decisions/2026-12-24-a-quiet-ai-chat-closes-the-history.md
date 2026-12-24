# A quiet AI chat closes the history

Each open AI chat has its own `recall mcp`. It kept the history open until the chat was closed, even when nobody asked anything for days. After its first search by meaning it kept a second process with the search model too. An open history can hold up work that needs the file alone, such as a new layout.

`recall mcp` now closes the history five minutes after the last answer that read it, and ends its model process with it. The next question opens both again. The AI app notices nothing else, because the helper itself stays.

## Choices

- **One clock, for everything the helper holds.** The history and the model go together.
- **Only questions that read the history count.** The greeting, pings and tool lists need no history. They don't open it or restart the clock.
- **Closing and answering can't overlap.** The same lock guards both. While an answer is being made, nothing is closed. A question that arrives during the closing waits for it and opens the history again.
- **The same history or none.** The helper remembers which file it had, with the time the file was made, and compares both before and after opening it. If the history was moved, replaced or deleted, it says so, as an open helper does.
- **The hide rules are read again before every answer.** If the settings file is gone, the last known rules still apply, as they did while the history stayed open.
- **The keys stay in the helper's memory.** An open history had them there already. Asking the Keychain again could bring up a password prompt in the middle of a chat, because an update may have replaced the program on disk.
- **A short wait, then an answer.** Opening waits up to ten seconds for another part of Recall. Then the helper says the history is in use, and the next question tries again.
- **The helper stays registered.** `recall quit` and updates still see it and can close it.
- **The model is named when its process starts.** An update can bring another search model while a chat stays open, and the numbers of two models can't be compared. The process refuses a name it doesn't know, and the search uses keywords.

`recall server run`, `recall ui --serve` and the Remote MCP link keep the history open as before.

## What it costs

The first question after five quiet minutes waits for the history to open, and a search by meaning waits for the model to start.

## Older helpers

A helper that was started by 1.0.2 or earlier keeps its history open until its chat is closed. It can't learn this. A new layout has to wait for those helpers to close, or ask them to with a stop request, which helpers since the session list understand.

See `HeldHistory`, `RememberedKeys`, the quiet tests in `HistoryMovedTests` and `QuietHistoryKeyTests`.
