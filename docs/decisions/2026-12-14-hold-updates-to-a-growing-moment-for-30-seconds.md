# Hold updates to a growing moment for 30 seconds

When a window's text keeps changing, for example a chat that is streaming an answer, ReCall read the window every 2 seconds and rewrote the same moment each time. Every rewrite deletes and re-adds the moment's whole text in the search index, and with FTS5 secure-delete on, that flush was about 15% of the app's CPU in a live profile on Dec 14, 2026. Redacting the text again on every read added more.

## What we chose

`CapturePipeline` takes a `shortestUpdateGap`. The live app sets it to 30 seconds. A capture that only adds lines to the last saved moment, and to any capture already held, less than 30 seconds after that moment was last written, is held in memory and returns `.held`. It is not redacted or written. Because a held capture is only ever replaced by one that keeps all of its lines, nothing it showed is lost, and a secret's label stays next to its value for the redactor. Any other capture writes the held capture first, then saves as before, so the end of a streamed answer is still saved. `forgetLastSaved` drops the held capture, the same as other unsaved screen text.

The default is 0, which keeps the old behavior for the command line tool and tests.

## What it costs

- Search can be up to 30 seconds behind a window that is still changing.
- If ReCall quits or crashes while a capture is held, up to 30 seconds of the newest text in that window is lost. Text that was already written is kept.

## Why not turn off secure-delete

Secure-delete is what makes deleted or replaced text unrecoverable from the database file. Updating less often keeps that guarantee.

## Where to look

- `Sources/RecallKit/CapturePipeline.swift`
- `Tests/RecallKitTests/MomentMergeTests.swift`: `growthIsHeldUntilTheUpdateGapPasses`, `heldGrowthIsSavedBeforeAnotherWindowStartsAMoment`, `forgettingTheLastSavedDropsHeldGrowth`, `aHeldLineIsKeptWhenTheNextCaptureDropsIt` and `aSecretInAHeldCaptureStaysMaskedAfterItsLabelScrollsOff`
