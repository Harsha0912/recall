# Unread window details say when all sound is silenced

The detail line for a browser window on another Space always ended with "system audio is silenced whenever that browser plays sound". That is true only for the browsers in `PlaybackMapping`. For any other app, such as Safari or Firefox, an unread window silences all system audio, even while the app is quiet.

The line now says so for those apps. The wording for mapped browsers is unchanged. When two apps share a name and one of them is not mapped, the line gives the stricter wording.

This changes text only. What is recorded or silenced stays the same.

The line is written before Recall knows whether it can see a mapped browser's sound process, and it does not know about per-app meeting recording. In those two cases the main status line is the one to trust.

This replaces the wording described under "Status says when a browser window is probably on another Space" in `DECISIONS.md`.
