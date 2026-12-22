# A review says when a call's sound started late

December 22, 2026

Before Recall records a call's sound, it runs a privacy check. That check can be slow, or wait for an earlier one, or the recorder can still be closing the last call. macOS can also take long to answer the start itself. The sound then starts late. Nothing failed, so the review could say its coverage was complete.

Now, if a call's sound starts more than **3 seconds** after the call was approved, the review says "Coverage is incomplete. Parts of this call may be missing." The time runs from the approval itself, so any wait before the start counts. If macOS never answers, no sound is recorded and the review is incomplete too. If Recall gives up on a start and tries again, that also marks the review incomplete. Nothing about what is recorded has changed.

The review shows one message about this. If Zoom's sound joined more than 3 seconds after the notes began, it says that Zoom's sound was on for only part of the call, and the message above isn't added.

## Limits

- **3 seconds is a guess.** Nobody has measured how long an ordinary start takes on a real Mac. It is one named value, `longestOrdinaryStart`, so it is easy to change. If ordinary starts take longer, too many reviews will show the warning.
- Recall can't know whether anyone spoke before the sound started, so a quiet late start gets the warning too.
- A shorter delay isn't mentioned, unless the start had to be tried again. That always marks the review incomplete.
- Approved means Recall confirmed the call and allowed its sound. That can be later than **Take Notes** was clicked. For Zoom it can be much later, and the message about Zoom's sound covers that wait. The review doesn't mention anything said before the call was detected.
- This covers a call's own sound, not the microphone or Call Mode.

The tests use generated sound and a test clock.
