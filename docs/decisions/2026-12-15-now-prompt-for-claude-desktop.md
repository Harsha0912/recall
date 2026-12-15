# Offer the current-context note as a now prompt

Claude Code gets the current-context note from the SessionStart hook, but Claude Desktop has no hook. Desktop shows MCP prompts as one-click entries, so a third prompt, `now`, gives Desktop users the same note. This is rank 30 in the feature ideas and is tracked as RECAL-117.

## What we chose

- `now` sits next to `standup` and `week` in `Sources/RecallServer/MCP/MCPTools+Prompts.swift` and is listed third by `prompts/list`.
- It reuses the existing note. `RecallQueries.currentContext(_:)` now calls an internal `currentContext(_:minutes:)` with the usual 30 minutes, and the prompt calls that with its own minutes. There is no new query, and the capture warning (Recall.app not running, paused) still comes first.
- The optional `minutes` argument takes only 30, 60 or 120 and defaults to 30, the same as the hook and the `get_current_context` tool. Any other value is an error, `minutes must be 30, 60 or 120.`, the way `standup` rejects a bad date. Three fixed values keep the note inside its byte cap with a useful amount of detail, and are easy to pick from a prompt form.
- The whole prompt text goes through `MCPTools.outgoing`, like the other two prompts.

## What it costs

- The note is redacted twice: once inside `currentContext(_:)` and once with the prompt text. Masks such as `[REDACTED:card]` do not match any rule, so the second pass changes nothing, and the note is small.

## Tests

`Tests/RecallServerTests/NowPromptTests.swift` checks the default call, `minutes` 60 and the rejected 45. `Tests/RecallServerTests/MCPTests.swift` checks the prompt names. `Tests/RecallServerTests/OutgoingRedactionTests.swift` checks that a card number in a window title is masked.
