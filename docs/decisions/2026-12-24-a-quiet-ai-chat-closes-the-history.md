# A quiet AI chat closes the history

Each open AI chat has its own `recall mcp`. It kept the history open until the chat was closed, even when nobody asked anything for days. After its first search by meaning it kept a second process with the search model too. An open history can hold up work that needs the file alone, such as a new layout.

`recall mcp` now closes the history five minutes after its last answer from it, and ends its model process with it. The next question opens both again. The AI app notices nothing else, because the helper itself stays.

## Choices

- **One clock, for everything the helper holds.** The history and the model go together.
- **Only questions for the history count.** Those are tool calls, prompts and resources, also ones with a wrong name. The greeting, pings and lists don't open it or restart the clock. The clock stands still while the Mac sleeps.
- **Closing and answering can't overlap.** The same lock guards both. While an answer is being made, nothing is closed. A question that arrives during the closing waits for it and opens the history again.
- **The same history or none.** The helper remembers which file it had, with the time the file was made, and compares both before and after opening it. If the history was moved, replaced or deleted, it says so, as an open helper does.
- **Opening again never upgrades.** The helper found the newest layout it knows when it started. If the file has an older one now, something else put it there, and Recall itself should deal with it.
- **The hide rules are read again before every answer.** If the settings file is gone, the last known rules still apply, as they did while the history stayed open.
- **The keys stay in the helper's memory.** An open history had them there already. Asking the Keychain again could bring up a password prompt in the middle of a chat, because an update may have replaced the program on disk.
- **A short wait, then an answer.** Opening waits up to ten seconds for an upgrade or another opening, and up to five more for each busy step in the database. Then the helper says the history is in use, and the next question tries again.
- **The helper stays registered.** `recall quit` still sees it and can close it.
- **The model is named when its process starts.** An update can bring another search model while a chat stays open, and the numbers of two models can't be compared. The process refuses another model's name, and the helper refuses a process that names another model or none. The search then uses keywords. Helpers from before this change send no name, and the process still answers them, because the models are the same so far. **The release that changes a model has to refuse requests without a name.**

`recall server run`, `recall ui --serve` and the Remote MCP link keep the history open as before.

## What it costs

The first question after five quiet minutes waits for the history to open, and a search by meaning waits for the model to start.

Cases where a chat that kept the history open would still have answered fully:

- The disk is full and Recall isn't running. Opening needs a little space, so the helper says it couldn't open the history and tries again at the next question.
- The question comes at the moment an update replaces the program. Search then uses keywords until the next quiet time.
- An update brought a new layout while the history was closed. This helper can't read it, says so, and asks for a new session, also at every later question. An open helper would have held that layout up instead.
- An update brought another search model. Search then uses keywords until a new session starts.

"Uses keywords" is about the usual search. A question that asks only for search by meaning gets an error instead.

## Older helpers

A helper that was started by 1.0.2 or earlier keeps its history open until its chat is closed. It can't learn this. A new layout has to wait for those helpers to close, or ask them to with a stop request, which helpers since the session list understand.

See `HeldHistory`, `RememberedKeys`, the quiet tests in `HistoryMovedTests` and `QuietHistoryKeyTests`.
