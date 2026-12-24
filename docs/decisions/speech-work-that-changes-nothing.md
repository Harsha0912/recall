# Skip speech work that can't change the result

- **The speech check stops at the first voice.** It asks whether a clip has any window with a voice, so one is enough. The windows before it are read in the same order and with the same model state as before. A clip without a voice is still read to the end.
- **The second speaker pass runs only when it can change a name.** It can't when a stretch has no line it may rename, or only one that already has a numbered name. One line without a name still gets the pass.

What follows from it:

- If the model fails after a voice was heard, the clip counts as speech. Before, it counted as unknown. Both keep the clip.
- When microphone and system sound are checked at the same moment, their windows can take turns, so one of the two can finish a little later than before.
- The offline speaker model loads, and if needed downloads, at the first stretch that needs it.
- `relabeledStretches` also counts stretches that were skipped.
