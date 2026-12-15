# Hide chosen apps and sites from Claude in the moment store, not in each tool

Two new `config.json` keys, `claudeHiddenBundleIDs` and `claudeHiddenHosts`, name apps and sites that Recall keeps recording but never shows to Claude. They sit next to `excludedBundleIDs` and `excludedHosts` in `UserSettings` and become `RecallConfig.claudeHidden`, a `ShareFilter` (`Sources/RecallCore/ShareFilter.swift`). `ShareFilter.hides(bundleID:url:)` is pure. An app matches by bundle ID, ignoring case, and also covers its `.app.` and `.webapp.` web apps. A site matches like `excludedHosts`, with its subdomains, through the same `ExclusionList` host code.

Tests: `Tests/RecallCoreTests/ShareFilterTests.swift`, `Tests/RecallStorageTests/HiddenMomentTests.swift`, `Tests/RecallServerTests/HiddenFromClaudeTests.swift` and `Tests/RecallCLITests/HiddenFromClaudeCommandTests.swift`.

## Where the filter runs

`MomentStore` has an immutable `hidden` filter, empty by default. Every read that returns moments or facts about them adds one SQL condition from `MomentStore.shownSQL`: `search`, `moments(from:to:)`, `recentMoments`, `newestMoments`, `moments(rowIDs:)`, `windowVisits`, `pageAddresses`, `appNames` and `appCount`. The condition calls a SQLite function, `recall_hides`, that every `Database` connection registers when it opens. The function runs `ShareFilter.hides`, so the SQL and the unit tests share one rule. Because the filter is in the `WHERE` clause, `LIMIT` counts only rows Claude may see, and a hidden app cannot crowd out the rest of a page.

The filter's rules reach the function as a JSON string literal in the SQL, with single quotes doubled. A bound parameter would need a new number in each query, and a named one can take a number that a later `?N` in the same query already uses. When the filter is empty, the condition is `1` and nothing extra runs. If the rules cannot be read, the function hides the row.

## How Claude-facing readers get it

`RecallDatabase.hiding(_:)` returns a view of the same connection whose `moments` store carries the filter. The one entry point is `RecallDatabase.openForClaude(in:)` in `Sources/RecallKit/ClaudeDatabase.swift`. It loads `config.json` and opens the database already filtered. It is used by:

- `ServerSetup.recordedQueries`, which serves `recall mcp` (every MCP tool, `recall://context/current` and the prompts), `recall hook session-start` and `recall context`. Its new `hidingFromClaude` argument defaults to true, so a new caller hides unless it says otherwise.
- `PromptSubmitHookCommand.keywordHits`, which calls `moments.search` directly.
- `recall search`.

If `config.json` has an error, these readers fail instead of sharing everything.

The filter is a property of the store a reader holds, not of the connection. The menu bar app records, serves its search panel and serves the search page on one connection, and those must keep showing everything. A per-connection switch would hide the person's own history from them, or show hidden apps to Claude, depending on who set it last.

## What stays as it was

- Recording, the search panel and the search page. `ServerSetup.queries`, used by `recall server run` and `recall ui --serve`, passes `hidingFromClaude: false`, and the app's `LocalServer` uses the app's own unfiltered database.
- `recall transcript`. Transcript rows have no app or address, so there is nothing to match yet.

## What this costs

- HTTP `/v1/*` and HTTP `/mcp` are not filtered yet, in the app or in `recall server run`. The search page uses the same routes with its page token, so the fix is for `Router` to answer full-token requests from a filtered `RecallQueries` and page-token requests from the unfiltered one. That needs a filtered searcher as well, and is left to a follow-up.
- Video frames (`/v1/frames`, `/v1/frame`) and the copy-context hotkey are not filtered.
- Meaning search ranks vectors before the moment lookup drops hidden rows, so it can return fewer results than asked when a hidden app matches well.
- A hidden app's name still shows in `recall status` and in the app's own menus.
