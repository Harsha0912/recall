# Let a paired Mac copy authorization for another client

This extends [personal remote MCP](2026-12-20-personal-remote-mcp.md). Losing the first clipboard copy used to mean revoking every client. Now RemoteAccess saves a new random value in the Mac’s Keychain through RemoteAuthorizationStore, with interaction disabled. The cost is that anyone able to use the unlocked, active setup panel can copy it again. Clipboard tools may keep it. Recall never displays the value.

The owner-only pairing file holds identifiers, verifiers, the host and scope. Version 1 has only the original verifier. On an explicit copy, Recall adds a new value in Keychain, verifies the save and swaps in a version 2 file with both verifiers. RemoteMCP keeps the original registration, image rules and sessions. New pairings start at version 2 with one verifier. Older builds cannot open version 2.

A restart or request needs no Keychain read for this pairing. Copy checks the saved value against its verifier and rechecks availability. An inaccessible or missing item blocks copying without rotating access. Stop revokes all clients and removes the pairing even if Keychain cleanup fails. A failed cleanup can leave an unused item behind.

See RemoteAccessTests for generated clients and the upgrade path, RemoteSetupTests for the controls and RemoteClipboardTests for the independent 90-second copy lifetimes.
