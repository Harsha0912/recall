# Redact the whole screen before masking carried secrets

This changes how the `DECISIONS.md` entry "2026-12-13: Keep masking a secret after its label scrolls off screen" is carried out. That entry masks carried strings after the normal redaction. PR 489 moved the masking before the redaction, so that a carried string with `+` or `%` still matches before `redactURL` decodes the text.

Masking first hid text that the redactor needs. When only the start of an `sk-` key was on the last screen, for example because the rest of the key was below the window's edge, the next screen showed `[REDACTED:api-key]` with the rest of the key under it or after it on the same line. The rules no longer saw `sk-`, so the rest of the key was stored in plain text. A key or `Bearer` token that grows on its line between two captures was stored the same way.

## What we chose

`CapturePipeline` now runs the redactor over the whole screen text first. It then masks the carried strings in that text, runs `redactURL`, and masks the carried strings again, as before. Carrying can now only add masks to what redacting the screen alone would mask.

## What it costs

Each capture runs the rules over its text one more time. A carried string that a new match on the next screen covers only in part no longer matches exactly, so the part outside that match is not masked by carrying. We found no such case with the built-in rules.

## Where to look

- `Sources/RecallKit/CapturePipeline.swift`: `redactedMoment`
- `Tests/RecallKitTests/CapturePipelineTests.swift`: `carriedKeyStartDoesNotHideTheRestOfTheKey`, `wrappedKeyTailStaysMaskedAfterTheFirstHalfScrollsOff` and `carriedSecretWithPlusStaysMaskedWhenTheURLIsDecoded`
