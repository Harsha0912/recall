# Quit Recall asks its assistant connections to close themselves

`recall mcp` and `recall mcp-visual` are started by the assistant app, not by Recall. Before this change Recall kept no record of them. Quitting Recall left `recall mcp` answering from the database, and an update could leave an old copy running. Closing them meant quitting the assistant app.

## Decision

Each connection registers itself and leaves when asked. Recall never signals, kills or looks up a process by name, and never touches the assistant app.

- On start, a connection creates a file in the private `sessions` folder of its data folder and holds an exclusive lock on it until it ends. The file names the kind of connection, its process ID, its start time and the current boot. A connection counts as open only while its lock is held, on the same boot, by a process with that ID and start time. A file left by a process that ended is removed by the next reader.
- Quit Recall, `recall quit` and an update write `sessions/stop.json` with a reason and a hold time. Each connection watches the folder. An idle connection exits at once. A busy one writes the reply it is working on, then exits. After 10 seconds it exits anyway. The screen image relay ends when Recall closes its socket, or after the same 10 seconds, and exits without an error.
- While a stop holds, a new connection writes one line and exits with code 75 without starting. A quit holds for 30 seconds, so an assistant that restarts its server at once is turned away, but a later reconnect works as before, without the app. Recall clears a quit hold when it starts again. A quit never shortens or replaces an update hold.

See `Sources/RecallKit/RecallSessions.swift`, `Sources/RecallKit/SessionLease.swift`, `Sources/RecallServer/MCP/MCPDrain.swift` and their tests in `RecallSessionsTests`, `MCPDrainTests` and `PeerTransportTests`.

## Tradeoffs

- A connection started by a build without this change does not register. Recall cannot count or close it, and it runs until its assistant closes it.
- After a connection exits, the assistant shows the server as disconnected until the user reconnects it or starts a new conversation. Recall does not restart the assistant.
- A connection that is stuck inside the operating system can outlive its own 10 second limit. Recall reports it as still open and does nothing more.
- The update flow decides when to ask for an update hold and when to clear it. This change gives it the calls and leaves the update steps as they are.
