# Declined screen recording hides no failing speech

A failed transcription stayed hidden behind every missing permission. That was chosen on purpose in "Show Recording Limited while speech fails to become text", and its test covers a missing microphone permission. There it makes sense: no new speech is recorded, and access to the microphone comes first.

It doesn't fit declined screen recording. The microphone still records then, and nobody could tell that none of it becomes searchable. The menu now says "Recording Limited" with **Review Status…** in that case. It applies only while the microphone records. A missing microphone or Accessibility permission still comes first, and the older test is unchanged. This narrows the sentence about transcriptions in `2026-12-22-a-declined-permission-hides-no-other-failure.md`.

A failure left over from the sound of an earlier call doesn't count here, because that sound needs the missing permission itself.
