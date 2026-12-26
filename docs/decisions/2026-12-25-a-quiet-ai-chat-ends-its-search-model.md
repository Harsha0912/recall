# A quiet AI chat ends its search model

Each open AI chat has its own `recall mcp`. Its first search by meaning starts a second process that runs the search model, and that process stayed until the chat was closed. Ten open chats that had each searched once kept ten of them.

`recall mcp` now ends that process about five minutes after its last search. The next search starts it again. `recall server run` and `recall ui --serve` do the same. The app keeps its own model processes as before: one for indexing, and one for Remote access after its first search by meaning.

## Choices

- **Only the model process ends.** The chat's own process stays, with its open history and its sharing rules, so every question is checked as before.
- **The quiet time starts when the last search is done.** The process is only ended while no search uses it. A search that arrives while it's about to end keeps it, and one that arrives just after gets a new one.
- **The model is named when its process starts.** An update can bring another search model while a chat stays open, and the numbers of two models can't be compared. The process refuses another model's name before it loads anything, and the chat refuses a process that names another model or none. The search then uses keywords. Chats from before this change send no name, and the process still answers them, because the models are the same so far. **The release that changes a model has to refuse requests without a name.**
- **Each search first looks whether the model is still on this Mac.** So a search doesn't start a process for a model that was removed, which would download it again. Only a removal in the same moment can still slip through.

## What it costs

The first search by meaning after a quiet time waits for the model to start.

Without the model, a normal search uses keywords and says so, and a search only by meaning returns an error. `ask` uses words too, but doesn't say so, as in any chat that started without the model.

If the program was moved or deleted while a chat is open, the model can't start again after a quiet time. A process that kept running would still have answered.

If someone goes back to a Recall from before this change while a chat stays open, that chat's next model process names no model. The chat then uses keywords until it is opened again, and each search by meaning still waits for that process to load. The same check holds for the app: if it kept running with an older program beside it, indexing would wait until the app is restarted. No text is lost or marked as failed.

See `WorkerEmbeddingEngine`, `WorkerEngineTests`, `QuietHelperTests` and `ServiceSearchTests`.
