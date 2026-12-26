# Review a completed meeting locally

The permitted transcript supplies a first draft of timestamped excerpts. Closing the window discards the title,
labels and notes. Copy Notes exports those fields, including a warning about
unverified Calendar suggestions. Copy Meeting Context exports only the interval,
instructions and any labels, with their source. The user controls both clipboard
writes. The window never pastes, sends or saves a draft.

The preview reads up to 500 transcript segments and checks one more to flag a
partial result. Zoom reads microphone segments only. Its context request also
asks for microphone evidence only. An external agent controls how it follows
that request. Other providers can show microphone and system audio. Unrelated
speech may fall inside the interval. Source labels never identify speakers.

Apply built-in redaction and withhold segments crossing the bounds or touching
hidden observations or intervals. Fail closed above 10,000 window observations.
A failed read and an empty permitted preview have distinct messages. Refresh
clears the old preview and checks the same interval for late transcripts.

The app retains the window owner, supplies access checks and closes the review on
lock, deletion or database shutdown. Closing cancels work and clears the draft.
Synchronous reads may finish after cancellation. The window rejects stale results
and checks access before returning content or writing the clipboard. Timestamps
are selectable text. They cannot open screen images or the unfiltered timeline.
A hidden observation also withholds speech starting at its last instant.

An unchanged draft refreshes alongside late transcripts. Edits take priority.
A second meeting cannot silently replace a draft with edits. Lock, a changed
hidden-app filter or loss of data access clears the review. A checked invitation
loses access when Calendar permission ends. Since December 22, edits survive a lock
in memory: see [`2026-12-22-keep-edited-meeting-notes-while-locked.md`](2026-12-22-keep-edited-meeting-notes-while-locked.md).
