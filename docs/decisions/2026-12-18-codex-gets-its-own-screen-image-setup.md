# Let Codex request approved screen images

Codex can pass an MCP image result to a model with image input. Existing Recall connections expose only text. Users who enabled text search must be able to keep that choice when they update.

## Decision

Make Codex a distinct visual client alongside T3 Code and Claude Code. Keep the original `recall` entry. Use `recall-visual` only after explicit setup. Both servers offer text tools, so the setup explains that text can leave the Mac without image approval.

`recall connect --client codex --visual` reads the server list using the Codex CLI. If the name is free it registers the client and passes the signed Recall executable and relay arguments directly to `codex mcp add`. The app displays the same setup command with both paths quoted. Showing it makes no registration. The command leaves a matching entry alone and refuses an unreadable list, a disabled server or a different launch configuration.

The new client owns `visual-codex.json` and its own connection receipt. Its registration identifies the setup. The running app must still validate the relay and its signed parent process, pair the session and present the candidate pictures. A tool permission in Codex cannot stand in for [approval in Recall](2026-12-17-screen-stills-need-an-approval-for-each-moment.md).

The signed Codex CLI uses the identifier `codex`. Show that exact identifier with the signing team on the approval sheet. This display rule grants no trust. The user can compare the launcher with the session in Recall.

## Tradeoffs

- Codex CLI setup applies across projects for that Codex user. A client unable to show an approval prompt may decline the tool before a request reaches Recall.
- If adding the server fails, another attempt reuses the registration. The local registration alone does not establish a working connection.
- Codex starts MCP servers when a session starts. Idle sessions can occupy one of the four connections shared by visual clients. When Recall is closed or the switch is off, the visual server can fail to start.
- Revoking removes the local registration first, even if Codex is unavailable. The CLI asks Codex to remove a matching launch, including its server-specific settings, and checks the list again. Removing access in Recall leaves Codex settings to the user.
- A session already open in another process must stop answering text requests too. All visual relays check their registration before serving a request and again before handing a reply to the transport. Revoking cannot recall a reply already handed off.
- Returning to an older build can leave a Codex entry it cannot use. Revoke it before switching back. The recording and image defaults, approval checks and storage schema are unchanged.
