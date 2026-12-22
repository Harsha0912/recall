# Text-only remote pairings have no session

Restarting Recall, for example to install an update, dropped every remote MCP session. The pairing, address and key were kept, but a client that sent its old session ID got HTTP 404. Three stock MCP SDKs did not recover from that by themselves, so someone had to reconnect the client.

## Decision

A remote pairing that does not include images gets no `Mcp-Session-Id` when it initializes. The ID is optional in MCP, and text requests already worked without one. With no ID, nothing goes stale, so the next request after a restart is answered.

Pairings that include images keep their sessions. Each image request and approval belongs to one session, so those clients still need a new session after a restart. A client without a session never gets image tools, even if the pairing later includes images.

Every request is still checked by itself for the host, the key, revocation, pause and lock. A reply that is ready when access is paused is still withheld.

## Consequences

- A text-only client also continues after a pause or an unlock without a new handshake. It gains no access, because the same key could already open a new session.
- An ID from before this change still gets 404. That client reconnects once.
- Because a returning client sends no new handshake, the Remote MCP window says that clients with the current authorization can connect instead of waiting for a first handshake. For text-only pairings, the last authenticated setup time comes from the client's `notifications/initialized` message, which needs the key but is no longer tied to one `initialize` request.
- A request sent while Recall is closed still fails. In a trial with generated history, the TypeScript SDK client recovered on its next request, but the two Python SDK clients exited and needed a new connection. Recall cannot change that.
