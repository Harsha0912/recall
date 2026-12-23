# The Remote MCP link waits for the update guard

After an update, the old version's guard watches the new app until its library has been open for 30 seconds. The Remote MCP link is a second process from the same program file. The guard of 1.0.1 can take it for the app, see no status, and stop it after five minutes. Remote access is then blocked.

- The link starts only once no guard holds `update-guard.lock` and nothing runs from the kept copy. Recall looks about once a second and never keeps the lock itself, because a guard that can't get it gives up. The guard of 1.0.1 holds that lock for as long as it watches.
- **Every later version must keep this,** because someone can update from 1.0.1 to any of them. A test keeps the lock's file name.
- Recording and quitting never wait for it. Remote access starts about half a minute later after an update, and Remote MCP says that it's waiting.
- An app whose own update is being prepared doesn't wait. If someone cancels that quit, its guard can stay for an hour.
- If the lock stays taken, the link starts after 35 minutes awake. **Retry Connection** starts that wait again. That is longer than the guard waits for a slow start.

This can't help when 1.0.1 itself runs again, after a failed update or after going back. Its guard can then say by mistake that nothing is being recorded. It stops nothing. The release notes of 1.0.2 should say so.

Rejected: a different program file for the link. It would change what is signed and checked in every release.

**Not proven:** found by reading, and tested with made-up locks. Before 1.0.2 is released, it needs a practice update from the real 1.0.1 with a helper running.

See `UpdateWatch` and `RemoteAccess`.
