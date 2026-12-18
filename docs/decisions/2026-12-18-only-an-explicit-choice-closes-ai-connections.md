# Only an explicit choice closes AI connections

Recall can ask each running `recall mcp` and `recall mcp-visual` to close. That ends the AI app's access to Recall until the user reconnects the server in that app or starts a new session. AI apps differ in whether and when they start a closed server again.

## Decision

- **Quit Recall** in the menu stays as it was: it quits the app and leaves standalone text connections open. It keeps its place as the last item.
- A new menu item, **Quit & Close AI Connections**, sits just above it. It quits the app and asks every connection to close.
- `recall quit` closes connections too, because a person typing it in a terminal is asking for everything to stop. `recall quit --app-only` quits only the app, for an installer or script that wants the plain menu behaviour.
- The update flow quits through the same path as **Quit Recall**, so a routine update that keeps the same data layout can leave standalone text helpers running. Screen image sessions end when Recall closes its listener.
- `recall quit` counts the open connections before it asks them to close, so a connection that exits at once is still counted as closed.

The label says "Close AI Connections", not "Disconnect", because **Disconnect** in AI Apps already means removing the entry from the client's settings.

## Tradeoffs

- After a plain quit or an update, an open `recall mcp` keeps answering from the database without the app, as it did before connections could be closed. `get_current_context` says Recall.app is not running.
- Two quit items sit next to each other. The one that changes the least is last, where people expect Quit.
