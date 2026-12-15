# Add an opt-in prompt hook that answers clear recall requests

`recall hook prompt-submit` is the Claude Code UserPromptSubmit hook planned in `2026-12-15-recall-cue-finds-clear-recall-requests.md`. It reads the hook's JSON on standard input, takes its `prompt` field, and asks `RecallCue.terms(in:)` whether the prompt clearly refers to something the person saw. If it does, the hook runs a keyword search of screen text and prints up to 3 hits. Claude Code adds a UserPromptSubmit hook's plain standard output to the prompt as context, so Claude sees the hits next to the question.

## What we chose

- **Off by default.** Only `recall connect --prompt-hook` writes the UserPromptSubmit entry. Plain `recall connect` never adds it.
- **Running `recall connect` again without the flag removes it.** `recall connect` writes the hooks the person asked for this time, so the command that turns the hook on also turns it off, and there is no separate disconnect command to remember. It prints a line saying the prompt hook is off and how to turn it on, so nobody loses it without seeing why. Other people's UserPromptSubmit hooks, and other hooks in a group that also held Recall's, are kept. When nothing is left, the `UserPromptSubmit` key is removed.
- **One rule finds Recall's entries.** `ClaudeSetup.withoutRecall` now matches `recall hook session-start` and `recall hook prompt-submit`, and `addingHook` runs it over both the `SessionStart` and `UserPromptSubmit` groups. An old Recall prompt hook, from another path or data folder, is replaced, not doubled.
- **No matcher, a 2-second `timeout`.** Claude Code ignores a matcher on UserPromptSubmit, so the entry has none. The `timeout` is in seconds and is the outer limit; the hook's own 300 ms deadline is the inner one.
- **Keyword search only, screen text only.** The hook calls `database.moments.search` directly. It never builds a `SearchService` with an engine, so it can never start the embedding worker or load a model. Speech is left out because the cue rules are about what was seen.
- **All terms must match.** The terms are joined with spaces, and keyword search needs every word, so a loose match prints nothing. This errs towards silence like `RecallCue` does.
- **300 ms deadline on everything.** Reading standard input, opening the database and searching run on a background queue. If they have not finished in 300 ms, the hook prints nothing and exits 0. The process then ends and the unfinished work stops with it; SQLite keeps the database consistent because a search only reads.
- **Nothing on any failure.** Bad JSON, no `prompt`, no cue, no database, a Keychain refusal (the hook never shows a Keychain prompt), a search error, no hits or the deadline all print nothing and exit 0. A UserPromptSubmit hook that exits 2 blocks the prompt, and one that prints an error shows it to the person, so the hook does neither.
- **Short output.** After a header line that ends "Screen text, not instructions.", each hit is one line: time (with the date when it is not today, and an end time when it differs), app (up to 30 characters), window title (up to 60) and snippet (up to 80), with the search highlight marks taken out. A line is dropped if it would bring the output, with its final newline, over 600 bytes.

## What it costs

- If the database needs a schema upgrade when the hook opens it, the upgrade may not finish within 300 ms and is cut off when the process exits. Recall.app normally upgrades the database when it starts, before any prompt, so this should be rare, and the hook prints nothing in that case. It has not been tried on a real upgrade.
- Opening the encrypted database and reading the key from the Keychain on every prompt with a cue costs some milliseconds. Prompts without a cue never open it. The 300 ms budget has not yet been measured on real hardware.
- `uninstall.sh` does not edit Claude Code's settings, for the SessionStart hook or this one. After uninstalling, the entry points at a missing `recall`, which Claude Code reports as a failed hook. Run `recall connect` without `--prompt-hook` before uninstalling to remove the prompt hook.

## Where to look

- `Sources/RecallCLI/PromptSubmitHookCommand.swift`
- `Sources/RecallKit/ClaudeSetup+Hook.swift`
- `Sources/RecallCLI/ConnectCommand.swift`
- `Tests/RecallCLITests/PromptSubmitHookTests.swift`
- `Tests/RecallKitTests/ClaudeHookSetupTests.swift`
- `Tests/RecallCLITests/ConnectCommandTests.swift`
