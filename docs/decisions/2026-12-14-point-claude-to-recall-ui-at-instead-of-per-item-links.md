# Point Claude to recall ui --at instead of linking each MCP item to the search page

## What we chose

MCP answers carry no link to the search page. Instead:

- `recall ui` takes `--at <time>`. It asks the server for a fresh one-time ticket, as plain
  `recall ui` does, and opens `http://127.0.0.1:3939/ui/#ticket=...&at=1797240600`. The page
  reads `at=` and sets its Custom time filter to 30 minutes either side.
- `--at` reads the same times as the MCP and CLI `since` and `until` parameters, through
  `QueryParameters.date(from:now:)`: ISO 8601 with or without fractional seconds, a date such
  as `2026-12-14`, `2h ago` or `2h`, `today`, a clock time such as `14:05`, and also Unix
  seconds. So Claude can pass an item's `startedAt` as it came back, or the time it showed the
  user.
- `--at` refuses times before 2000 or from 2100 on. That catches Unix milliseconds, a bare
  small number and mistyped years, instead of opening the page on an empty range.
- The MCP instructions gain one sentence: to show the user a moment on their search page, tell
  them to run `recall ui --at <time>` with an item's `startedAt` or the time Claude showed.

## Why not a link on each item

We first tried a `link` such as `http://127.0.0.1:3939/ui/#at=1797240600` on every search hit,
timeline entry and recent activity line.

- It cost about 45 to 50 bytes per item. Search previews fit fewer hits in their byte budget,
  and timeline pages grew past the budget they share with REST, for links Claude rarely needs.
- Clicking it led nowhere. The page needs a one-time ticket to get its read-only token, and a
  link in Claude's context must not hold a ticket or token, so a new tab opened on the page
  asked the user to run `recall ui` anyway.
- It needed the server port threaded through `recall mcp`, the HTTP server, `MCPServer`,
  `MCPTools`, the search line formatter and the activity note.

One sentence in the instructions costs about 150 bytes once per session, and the command it
names works.

## What it costs

- The user runs a command instead of clicking. Claude has to give them the time.
- A clock time such as `14:05` means the latest one before now, as for `since`, so it may be
  yesterday's if it is not yet 14:05.

## Where to look

- `Sources/RecallCLI/UICommand.swift`: `--at` and `seconds(from:now:)`
- `Sources/RecallServer/QueryParameters.swift`: `date(from:now:)`
- `Sources/RecallServer/UI/SearchPageLink.swift`: `adding(at:to:)`
- `Sources/RecallServer/MCP/MCPServer.swift`: the instructions sentence
- `Tests/RecallCLITests/UIAtOptionTests.swift`, `Tests/RecallServerTests/SearchPageTicketTests.swift`,
  `Tests/RecallServerTests/MCPTests.swift`
