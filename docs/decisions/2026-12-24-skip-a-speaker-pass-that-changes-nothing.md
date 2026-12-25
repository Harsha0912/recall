# Skip the second speaker pass when it can't change a name

The second speaker pass runs only when it can change a name. It can't when a stretch has no line it may rename, or only one that already has a numbered name. One line without a name still gets the pass.

This narrows "2026-11-29: Speaker names come from two passes" in `DECISIONS.md`: the second pass no longer runs for every stretch.

What follows from it:

- The offline speaker model loads for each stretch that needs it, and downloads at the first one if it's missing.
- `relabeledStretches` also counts stretches that were skipped.

Where to look: `SpeakerRelabel.canChange` and `StretchRelabeler.turns` in `Sources/RecallAudio`, and `SpeechStretchTests`.
