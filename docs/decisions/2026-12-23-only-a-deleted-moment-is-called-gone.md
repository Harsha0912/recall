# Only a deleted moment is called gone

December 23, 2026

Recall said "no longer available" whenever it couldn't show a moment, a frame, a timeline or a sound. That is right after a deletion. After a busy database, an unreadable file or a lost connection to Google Drive, the recording is still saved, so the sentence was wrong.

- **Moments and frames:** "This moment is no longer available." appears only when the lookup finds that it is gone. After any other error: "Recall couldn’t load this moment."
- **Timelines, and the screen beside speech:** after an error, Recall says it couldn't load them. A timeline that loses its content or its access says that Recall can't show it right now.
- **Sound:** the reason isn't passed on, so the sentence fits every reason: "This audio can’t be played. Your transcript is still here."
- **Copying:** if Recall can't check whether a moment is still saved, it copies nothing and says "Couldn’t copy. Try again."

With Google Drive turned off, a frame whose file isn't on this Mac counts as not loaded, because its copy can still be on Drive.

Tests: `OpeningProblemTests.swift`, `MomentMovieTests.swift` and `SearchFlowTests.swift`.
