# Show Recording Limited while speech fails to become text

Someone testing Recall often talks while it records and then searches for what they said. Before this change, the menu kept saying Recording with a fresh line such as Screen 3s · Mic 4s ago even when every saved microphone clip failed to transcribe, for example because the speech model could not load. The audio was saved, but none of it could be found by search, and the menu offered no way to see why.

## Decision

While a saved microphone clip is being processed, the recording menu also says “Processing mic audio…”. This can include catching up on an older clip. It does not confirm whose voice was recorded or that a transcript will appear. Warnings, paused, asleep and locked states take priority.

The Transcription source line now reports failures per stream. A microphone failure keeps the old wording, `N failed, last: …`. A system audio failure reads `N failed in system audio, last: …`. Each clause stays until a live clip transcribes successfully in that stream or a retry saves that particular clip. The failure count still covers the entire session.

The menu treats a current microphone failure like any other partial source failure. It shows Recording Limited, hides the saved ages line and offers Review Diagnostics…, which lists the full Transcription line. A system audio failure does the same only while call mode records system audio. Outside a call, Diagnostics still shows it, but the menu keeps Recording and saved ages because the microphone is fine.

A backlog (`waiting`, `clips pending`), `empty with sound` and clips kept for the next launch are not failures and leave the menu as it was. Paused, locked, asleep and missing permissions still take priority. `TranscriptionCounts` and the `recall transcribe` output are unchanged.

The rules are in `TranscriptionPipeline.statusLine` in `Sources/RecallAudio/TranscriptionPipeline.swift` and `MenuState.sourceFailure` in `Sources/RecallApp/MenuModel.swift`. The checks are in `Tests/RecallAudioTests/StreamFailureStatusTests.swift` and `Tests/RecallAppTests/MenuSpeechHealthTests.swift`.

## Tradeoffs

- An unreadable saved clip also counts as a failure. Catching up on a different clip will not dismiss that warning.
- A different wordless clip neither revives a cleared failure nor replaces the reason for an active one. Retrying the failed clip itself clears the error when the retry finishes, including when no words are found. A separate snapshot keeps this distinction in the menu without changing CLI counters.
- A system audio failure from an earlier call is kept until system audio transcribes again. When the next call starts, the menu can show Recording Limited until its first system clip transcribes.
- When both streams fail, the line shows two counts instead of one total. Anything that read the single total from this line now has to add them.
- The menu icon and its tooltip still say Recall is recording, as they do for other partial failures.
