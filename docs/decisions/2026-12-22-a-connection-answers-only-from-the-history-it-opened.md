# A connection answers only from the history it opened

`recall mcp`, the local server and the remote link keep `recall.db` open. Since December 24, `recall mcp` closes it after five quiet minutes and opens only the same file again, see [A quiet AI chat closes the history](2026-12-24-a-quiet-ai-chat-closes-the-history.md). If someone deletes, moves or replaces the data folder, macOS keeps that open file alive. The connection could keep answering from it. It could also write `claude-status.json` at the old path, which brought back a deleted folder or landed in another history.

`RecallDatabase` now remembers which file it opened. `isInPlace` checks that the data folder still leads to that same file. `MCPServer`, `RemoteMCP` and `Router` check it before a request starts and again when the answer is ready. This includes a picture. If the check fails, the answer is a short error that says to restart Recall and reconnect. The app's picture channel sends the same error for tools, prompts and resources. Other messages there still close the connection. **Copy Context** makes the same two checks and copies nothing if the history changed.

While opening a database, `RecallDatabase` compares the file and its version before and after. If they differ, it opens again, up to three times. A new file on an exFAT drive needs this, because its file number changes on the first write. AI sharing rules are read after the database opens, so they come from the same folder. If the file never settles, recording works but connections refuse to answer. If the file is gone, opening stops with an error, so a retry does not bring back a deleted folder.

## Keep the connection open, but never switch histories

The connection stays up and refuses, so the assistant can show why. A process that exits looks like a crash in most chat apps. It does not open the new history either. The chat already holds answers from the old one, and each history has its own hidden apps and sites. A new connection starts with one history and its own rules.

If the same file comes back to the same place, the connection works again. It is still the history it opened.

## Never write into another history

`HistoryPlace` opens the folder first, checks that it holds the right database, then writes inside that open folder. It never creates a folder that was there before. The local server will not start listening or create a token once its history is gone.

## What it costs

Each request adds about six quick file lookups at most. Nothing runs between requests.

- Overwriting the contents of `recall.db` in place keeps the same file, so this check does not notice it.
- An answer already sent cannot be taken back. A change in the instant between the last check and the send can still slip through.
- Some writes still use the folder's path right after a check or while opening: the local server's token, its pause request, the AI app setup receipt, the session file, the picture connection record and the lock file. A change in that instant could still put one of them in the wrong folder.
- An idle connection keeps a deleted database file on disk until it closes. For `recall mcp` that is at most five quiet minutes.
- The app still checks every 5 seconds before it closes its own windows and stops recording. Saves in that time go to the old file. After that, the local server and the remote link stop, so a client sees a closed connection.

`HistoryMovedTests` covers deletion, a move, a replacement and a changed folder link, before and during a request. It also covers Recall's own cleanup, which keeps the same file. `OpenedFileTests` covers a swap, a move or a deletion while the database opens.
