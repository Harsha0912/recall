# Only a deleted moment is called gone

December 23, 2026

Recall said "no longer available" whenever it couldn't show a moment, a frame, a timeline or a sound. That is right after a deletion. After a busy database, an unreadable file or a lost connection to Google Drive, the recording is still saved, so the sentence was wrong.

- **Moments and frames:** "This moment is no longer available." appears only when the lookup finds that it is gone. After any other error, except for a frame without a connection: "Recall couldn’t load this moment."
- **Timelines, and the screen beside speech:** after an error, Recall says it couldn't load them. A picture beside speech can also need the connection. A timeline that loses its content or its access says that Recall can't show it right now.
- **Sound:** when it can't be loaded, one sentence fits every reason except a missing connection: "This audio can’t be played. Your transcript is still here."
- **No connection to Google Drive:** after a restore, a recording can be missing on this Mac and only play from Google Drive. If Recall can't reach Google then, it says that the video or audio isn't on this Mac and to check the internet connection. It doesn't say that the recording is on Google Drive, because it can't know that at that moment. The last words fit the place: "try again" beside the Timeline's button, "open this again" in the details, and "open the timeline again" for sound there, which isn't tried again by itself.
- **Copying:** if Recall can't check whether a moment is still saved, it copies nothing and says "Couldn’t copy. Try again."

With Google Drive turned off, a frame whose file isn't on this Mac counts as not loaded, because its copy can still be on Drive.

Tests: `OpeningProblemTests.swift`, `MomentMovieTests.swift`, `SearchFlowTests.swift`, `SpokenSoundRecheckRegressionTests.swift` and `TimelinePlayerTests.swift`.
