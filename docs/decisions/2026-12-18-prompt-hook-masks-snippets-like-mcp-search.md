# The prompt hook masks search snippets the same way as MCP search

Search snippets wrap matched words in `**`. The prompt-submit hook removed every `**` from the app name, window title and snippet before masking them, and the removal was not literal. Removing the marks can change what a rule sees. A key followed by `**` and a letter is masked as written, but once the marks are gone it is one character too long to match, so the hook printed it unmasked.

## What we chose

- The hook masks app names, titles and snippets with `OutgoingText.snippet`, the check MCP search already uses. It masks both the marked and the unmarked text. If the two disagree, it shows `[REDACTED:snippet]` instead of the snippet.
- All three fields lose the literal marks after masking. A title can contain the same punctuation as a search highlight.

## What it costs

- A snippet whose two forms disagree is withheld whole from the hook's note.
- As before, a title with literal `**` loses those marks.
- Newlines are still joined into spaces after masking, in the hook and in MCP search. A label and its value on separate lines are not masked by the assignment rules in either path.

## Where to look

- `Sources/RecallCLI/PromptSubmitHookCommand.swift`, `Sources/RecallServer/MCP/OutgoingText.swift`
- `Tests/RecallCLITests/PromptSubmitHookTests.swift`: `aSnippetIsMaskedWithAndWithoutItsHighlightMarks`, `everyHookFieldUsesTheSameMaskingBeforeRemovingMarks`
