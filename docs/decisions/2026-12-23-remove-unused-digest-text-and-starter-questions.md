# Remove digest text and starter questions until something uses them

Two helpers for planned features had tests, but nothing in Recall called them. They are deleted together with their tests:

- **Digest text** in `RecallKit`. `DigestInput` turned a day into text for a model, and `DigestSections` and `DigestMarkdown` held and laid out its answer. The "Digest Markdown" line in the `DECISIONS.md` entry "2026-12-05: Why her browser and parsing fixes are shaped as they are" says why the layout is fixed. `get_digest` builds its recap with `DayRecap` and never used them.
- **Starter questions** in `RecallKit`. `2026-12-15-starter-questions-from-topics-and-sessions.md` describes them. The menu that would show them was never built.

Those decisions still stand for whoever builds the features. Only the unused code is gone.

## What it costs

Whoever builds one of these features has to bring its code back from Git. Commit `9de3e63b7` still has both: `DigestInput.swift`, `DigestMarkdown.swift`, `DigestSections.swift` and `StarterQuestions.swift` in `Sources/RecallKit`, with their tests in `Tests/RecallKitTests`. Nothing changes for people who use Recall.
