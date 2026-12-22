# Check the whole speech in Recall's own windows

Before Recall records one of its own windows, it checks that everything the window shows is still saved. Saved speech is identified by a number, and a number can be used again.

## Decision

Shown speech counts as saved only if its number, stream, times and text all match, by the same rule search results use. A changed speaker name does not matter. The check of what lies beside a shown memory compares the number, stream and start time.

## Consequences

If the text or times of shown speech change while a window is open, the window is left out until it shows the current speech.

Tests: `newSpeechWithAReusedNumberNeverStandsInForDeletedSpeech` in `OwnWindowRecorderTests.swift`.
