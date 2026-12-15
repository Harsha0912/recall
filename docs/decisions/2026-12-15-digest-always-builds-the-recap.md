# Build every digest from the database and never read a digests file

`get_digest`, `GET /v1/digest` and the `standup` prompt used to return `<data folder>/digests/<date>.md` whenever that file existed, and built the rules recap only when it did not. Nothing in Recall writes that file: no code in `Sources` or `scripts` creates a `digests` folder. Now `RecallQueries.digest` in `Sources/RecallServer/RecallQueries.swift` always builds the recap with `DayRecap` from the moment store.

This replaces the part of the `DECISIONS.md` entry "2026-12-10: `get_digest` builds a recap by rules until a written digest exists" that says a written digest file still wins whenever one exists.

## Why

The file was read straight from disk, so it skipped the hide-from-Claude filter that `MomentStore` applies to every read (see `2026-12-15-hide-apps-and-sites-from-claude-in-the-store.md`). Any file someone or something dropped in that folder would reach Claude whole, including apps and sites the person chose to hide. The recap reads `windowVisits` and `moments(from:to:)`, which both carry the filter. Outgoing redaction still applies to the recap as before.

## What it costs

A model-written digest (#7), when it comes, cannot just drop a file in `digests/` to take over the tool. It will need to go through the database, or a reader that applies the same filter.

## Tests

- `digestIgnoresAPlaintextFileAndBuildsTheRecap` in `Tests/RecallServerTests/RESTEndpointTests.swift` writes a `digests/2026-11-28.md` file and checks the answer is the recap.
- `theStandupPromptIsListedAndUsesTheDaysRecap` in `Tests/RecallServerTests/MCPTests.swift` and `theStandupPromptMasksACardNumberInTheRecap` in `Tests/RecallServerTests/OutgoingRedactionTests.swift` now seed a moment on that day instead of a file.
