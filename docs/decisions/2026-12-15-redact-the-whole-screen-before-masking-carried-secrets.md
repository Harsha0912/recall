# Redact the whole screen before masking carried secrets

This changes how the `DECISIONS.md` entry "2026-12-13: Keep masking a secret after its label scrolls off screen" is carried out. That entry masks carried strings after the normal redaction. PR 489 moved the masking before the redaction, so that a carried string with `+` or `%` still matches before `redactURL` decodes the text.

Masking first hid text that the redactor needs. When only the start of an `sk-` key was on the last screen, because the rest of the key was below the window's edge, the next screen showed `[REDACTED:api-key]` with the rest of the key under it or after it on the same line. The rules no longer saw `sk-`, so the rest of the key was stored in plain text. A key or `Bearer` token that grows on its line between two captures was stored the same way.

## What we chose

When a secret remains visible, `CarriedMasks` tracks its position as each rule replaces newly detected secrets. An overlapping replacement expands the protected span to cover both matches. The pipeline applies the carried masks before decoding URLs, then checks the decoded text again.

## What it costs

Only captures with carried secrets need the extra redaction pass. The pipeline also tracks each occurrence of a carried secret on those screens. This protects a longer password when a newly detected card number covers only part of it, even after the password label scrolls out of view.

## Where to look

- `Sources/RecallCore/CarriedMasks.swift` and `Tests/RecallCoreTests/CarriedMaskTests.swift`
- `Sources/RecallKit/CapturePipeline.swift` and `Tests/RecallKitTests/CapturePipelineTests.swift`
