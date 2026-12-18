# Recall can ask its assistant connections to close themselves

`recall mcp` and `recall mcp-visual` are started by the assistant app, not by Recall. Before this change Recall kept no record of them. Quitting Recall left `recall mcp` answering from the database, and an update could leave an old copy running. Closing them meant quitting the assistant app.

## Decision

Each connection registers itself and leaves when asked. Recall never signals, kills or looks up a process by name, and never touches the assistant app.

- On start, a connection creates a file in the private `sessions` folder of its data folder and holds an exclusive lock on it until it ends. The file names the kind of connection, its process ID, its start time and the current boot. A connection counts as open only while its lock is held, on the same boot, by a process with that ID and start time. A file left by a process that ended is removed by the next reader.
- **Quit and Close AI Connections** in the menu and `recall quit` write `sessions/stop.json` with a reason and a hold time. Plain **Quit Recall**, the update flow's quit and `recall quit --app-only` do not; see `2026-12-18-only-an-explicit-choice-closes-ai-connections.md`. Each connection watches the folder, with a 5 second timer as a fallback. An idle connection exits at once. A busy one writes the reply it is working on, then exits. After 10 seconds it exits anyway. The screen image relay ends when Recall closes its socket, or after the same 10 seconds, and exits without an error. If the AI app has stopped reading, the relay exits 2 seconds after that.
- While a stop holds, a new connection writes one line, waits 1 second and exits with code 75 without starting, so an AI app that restarts it at once does not spin. A quit holds for 30 seconds, so an assistant that restarts its server at once is turned away, but a later reconnect works as before, without the app. Recall clears a quit hold when it starts again. A quit never shortens or replaces an update hold.

See `Sources/RecallKit/RecallSessions.swift`, `Sources/RecallKit/SessionLease.swift`, `Sources/RecallServer/MCP/MCPDrain.swift` and their tests in `RecallSessionsTests`, `MCPDrainTests` and `PeerTransportTests`.

## Tradeoffs

- A connection started by a build without this change does not register. Recall cannot count or close it, and it runs until its assistant closes it.
- What an AI app shows after a connection exits, and whether it starts one again on its own, is up to that app and has not been observed for each app. Recall does not restart the assistant.
- A `recall mcp` stuck inside the operating system can outlive its own 10 second limit. `recall quit` reports it as not closed yet and does nothing more.
- `recall server run`, started by hand in a terminal, does not register. Quitting does not close it. The local server inside the app closes with the app.
- Nothing in this change writes an update stop. An update owner that needs old connections gone, because the new build cannot share the data folder with them, calls `requestStop(.update, ...)` itself and clears it after launch. `stop.json` is read, merged and rewritten without a lock, so that owner adds one before a second writer can race a quit.
