# Link each MCP search hit and timeline item to the search page, without a ticket

## What we chose

The MCP tools now add a `link` to each item that has a time:

- each `search` hit, as a `link` field in JSON and at the end of the head in `format: lines`
- each `get_timeline` entry, as a `link` field
- each `get_recent_activity` line, at the end, for the time the window was first seen

The link is the plain search page address with the moment in the fragment:

```text
http://127.0.0.1:3939/ui/#at=1797240600
```

The number is Unix seconds, rounded down. The page reads `at=` since PR 333 and sets its
Custom time filter to 30 minutes either side. The port is `server.port` from config.json, or
3939. `recall mcp` reads it when it starts; the server's own `/mcp` route uses the port it was
asked to listen on.

The link carries no ticket, no page token and no server token. A bare link therefore cannot
open the page: the page keeps its token in one browser tab and asks for a new ticket
otherwise. So `recall ui` gained `--at`, which takes the number after `at=` (or an ISO 8601
time), asks the server for a fresh one-time ticket and opens
`.../ui/#ticket=...&at=1797240600`. The MCP instructions tell Claude to cite the link and to
tell the user to run `recall ui --at N`.

## Why

- A ticket in the link would be a secret in Claude's context, in transcripts and possibly in
  shared chats, and it would expire in two minutes anyway. A plain URL is safe to cite and
  still names the moment, so Claude can quote it and the user can see what it points at.
- Unix seconds are 10 digits, shorter than an ISO time, and need no escaping. A `+` offset in
  an ISO time would turn into a space in the page's `URLSearchParams`.
- The links are added in `MCPTools` after masking, so the REST API and its shared encoder are
  unchanged, and the redactor never sees or changes the link.

## What it costs

- About 45 bytes for each item. The search preview counts each hit with its link inside
  `MCPSearchPreview.budget` (480 bytes), and `MCPSearchLines` counts each line with its link
  inside the same budget, so a preview now holds fewer hits. When one hit alone is too big,
  the excerpt drops `link` after `url`, `windowTitle`, `speaker` and `app`.
- `get_timeline` pages are cut by `RecordEntry.pageByteBudget`, which is shared with REST and
  counts entries without links, so an MCP timeline page is up to about 45 bytes per entry
  longer than before. `get_recent_activity` has no byte cap. We did not raise any cap.
- `get_current_context` and transcript lines get no links, so its 1.3 KB note keeps the same
  content.
- In tests that start the HTTP server on port 0, the `/mcp` route's links name port 0.

## Where to look

- `Sources/RecallServer/UI/SearchPageLink.swift`: `at(_:port:)` and `adding(at:to:)`
- `Sources/RecallServer/MCP/MCPTools.swift`, `MCPSearchLines.swift`, `MCPSearchPreview.swift`
- `Sources/RecallServer/RecallQueries+Recent.swift`
- `Sources/RecallCLI/UICommand.swift`: `--at`
- `Tests/RecallServerTests/MCPPageLinkTests.swift`, `Tests/RecallCLITests/UIAtOptionTests.swift`
