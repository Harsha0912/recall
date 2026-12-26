# Recall ends a Tailscale command that its link left behind

The Remote MCP link is a small process of Recall that starts Tailscale's `funnel` command and ends it again. If the link process ends unexpectedly, Recall now ends that command itself.

- The link process writes down which command it started: process number, exact start time and program, in `remote-link.json` in the data folder. If it can't, it ends the command again at once, and Recall tries again later.
- Recall ends that command when the link process is gone, before it opens a new link, when remote access stops, and once at every start, also without a pairing. Quitting waits for that check.
- **It ends only its own.** Number, start time and program must match, the command must belong to the same user, and its link process must be gone. Otherwise Recall leaves it alone. With a pairing, Remote MCP then says that port 8443 is in use, or that access is blocked if Recall was closing its own link.
- It first asks the command to stop, and forces it after two seconds.
- Recall never changes Tailscale's settings for this.

**Known limits:**

- Only a running Recall can do this, so it also looks once at every start.
- Recall leaves a command alone when it has no record of it, or can't be sure that it's its own.
- While Recall runs, it notices a link that ended at its next check, up to about 45 seconds later. The link comes back after another try.
- Without a pairing, Recall tries only once per start.
- Someone who replaces Recall by hand while it runs has to open it again before the link works.

**Not proven:** the tests use a made-up program, not the real Tailscale. Before release, a run with the real one must show that the link comes up, that Recall ends the command when the link process ends unexpectedly, and that a new start ends one left behind, with and without a pairing.

Rejected: looking for any `funnel` command on port 8443. Someone else could have started it.

See `RemoteLinkLeftover` and `RemoteFunnel`.
