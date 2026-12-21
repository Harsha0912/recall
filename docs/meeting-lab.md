# Check a meeting offline

Can I recover a conversation, tell voices apart and see what was actually promised?

Use a clean Git checkout on an Apple silicon Mac with Xcode 26 or newer. Prepare the pinned SwiftPM dependencies once with `swift package --force-resolved-versions resolve` if the checkout has no package cache. That separate setup can use the network. Run the lab from the repository root with the dependencies present.

```sh
/usr/bin/python3 -IB scripts/meeting_lab.py
```

Keep stdout outside the checkout. It contains one JSON object, including on failure. Running again creates new temporary databases with in-memory keys and removes them after the run. SwiftPM can reuse its build folder. The command uses the existing offline build sandbox and never starts the app, plays audio, requests permissions or loads speech models.

| Exit | Product status | What to check |
| --- | --- | --- |
| 0 | `pass` | Every measured case passed. Unmeasured capabilities stay open. |
| 1 | `fail` | Inspect each case's `failures` and `metrics`. A guest can be labeled “Me” even with accurate words. |
| 2 | `inconclusive` | Read `reason`. Check the clean revision, dependencies, test completion and grader controls before drawing a conclusion. |

The ordinary Swift test job runs `RecallAppTests.MeetingLabTests.generatedMeetings()` and prints a sanitized `MEETING_LAB_RESULT` line. A passing Swift test means the experiment ran and the controls worked. The JSON `status` gives the product result. Keep the CI checkout revision with that line. The standalone command adds the revision, tree, toolchain, cleanup, test IDs and end-to-end `duration_ms`, including build time.

## What runs

| Case | Simulated time | Challenge |
| --- | ---: | --- |
| `pair` | 24 s | Two voices, a self-introduction and a final transcript saved after the first preview |
| `mixed` | 36 s | Two people near the mic, two on a single playback track, overlapping offers to call, a 5.1 s playback interruption while the mic continues |
| `room` | 36 s | The same four voices mixed onto the mic, including speech with no supplied speaker turn |
| `long` | 11 min | 220 turns, repeated words at different times, two playback voices |
| `held` | 30 s | Separate script, pitches, first speaker and missing turns, reserved for comparison |

Each seed sets the pitches of generated 16 kHz tones. Recall chunks, encrypts, stores and reads them back. The lab checks the central 100 ms of each 300 ms cell for sound. Audio counts estimate active time per stream. Overlap on one track counts once. The lab measures the gap between supplied playback buffers and checks that saved segments end before the gap and resume without bridging it. This check cannot identify a substituted tone, prove continuity inside a cell or measure physical capture.

The driver supplies timed words and anonymous turns to the real transcript builder, chunk transcriber and speaker assignment. Every save is retried against the same audio segment. The driver reads stored records, tentative introductions, full and mic-only notes previews, highlights and the exported draft with an absent invitee. Streams run sequentially at accelerated speed. `processing_us` measures work through draft export. `usable_note_us` is null if the previews or excerpts failed. Neither measures live latency.

## Reading the scores

The Python answer key stays outside Recall. After the fixtures close, the grader compares exact text, source, timestamps and multiplicity. It checks the preview before and after the late save. One utterance repeated at another time is valid. Speaker swaps count turns outside the best one-to-one mapping of observed groups to voices. Group numbers can change. Conflicting copies fail separately. A false “Me” on any copy counts once for that turn. Compare ungrouped and unnamed counts with expected turns. Assigning no groups fails the known turns.

`false_me_actions` counts action quotes misattributed to “Me” in the transcript. The notes check compares actions, decisions and questions with the reference. Both conflicting offers must remain separate, unverified and traceable to the original streams. It rejects extra claims and counts explicit owner wording outside quotes. A name mention or an invitation establishes no identity. The draft has no structured action owner, so `owner_identification` remains inconclusive. There is no acoustic recognition, identity verification, agent answer or test of correction and undo.

Keep the held script unchanged when comparing revisions. Compare case metrics with matching seeds and controls. Use the same machine and build state for timing comparisons. The synthetic controls include correct, absent, duplicated, misattributed and deliberately damaged results. They never supply the product observations.
