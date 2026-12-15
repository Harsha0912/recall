# Redact the current context and the prompts at the source

Text is redacted when it is captured, and MCP tool answers get a second pass through `MCPTools.outgoing`, which catches rows saved before newer rules and also checks titles and URLs. Three paths skipped that second pass: the SessionStart hook, Copy Context in the menu, and the `standup` and `week` MCP prompts, which only stripped hidden characters with `visible()`. This is rank 26 in the feature ideas.

## What we chose

- `RecallQueries.currentContext(_:)` now returns its note through `MCPTools.outgoing`. The hook (`Sources/RecallCLI/HookCommand.swift`), Copy Context (`Sources/RecallApp/AppDelegate+Context.swift`) and the `get_current_context` tool all call it, so they all get the pass from one place.
- The `get_current_context` tool now wraps the note with `MCPTools.content` instead of `textResult`, so the note is redacted once, not twice. The `recall://context/current` resource reads that tool, so it is covered too.
- The `standup` and `week` prompts use `outgoing()` instead of `visible()`. `outgoing()` calls `visible()` first, so nothing they did before is lost.
- `recall context` on the command line prints a note meant to be pasted into a chat, so it passes its note through `OutgoingText.shown`, the public form of `outgoing()`.
- The edit in `Sources/RecallServer/RecallQueries+Current.swift` is one line in the public entry point, away from the builder, so it does not clash with other open work on that file.

## What it costs

- The byte cap of the note is checked before redaction. A mask can be longer than the secret it hides, so a note with secrets can end a few bytes over `currentByteLimit`. The MCP tool already redacted after the cap, so this is not new.

## Tests

`Tests/RecallServerTests/OutgoingRedactionTests.swift` stores a raw test card number in a window title, a digest file and an app name, and checks that it comes out as `[REDACTED:card]` from `currentContext`, the `get_current_context` tool, and the `standup` and `week` prompts.
