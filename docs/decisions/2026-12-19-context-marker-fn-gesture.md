# Choose one or two Fn taps for a context range

The [time marker](2026-12-19-opt-in-context-time-marker.md) keeps Double Tap as the default so an existing user’s single Fn press cannot start a mark unexpectedly. Single Tap uses the same quick standalone press and release. The last release sets each boundary. Changing gestures clears partial input and retires old monitor callbacks. Finish or cancel an open range before changing gestures.

Only the gesture choice and the start of an open mark go into app preferences. Verification and test-hook launches skip both. The marker starts off on every launch, unless [a mark was still open](2026-12-22-marking-goes-on-after-a-restart.md). Both gestures use the existing passive monitors and availability checks. macOS can still act on Fn/Globe, so manual marking remains available.

A key pressed before Fn can overlap the entire tap. The controller counts outstanding key presses while listening, ignoring repeat increments. It never reads characters or keeps key identities. If a release was missed, the tap stays rejected. On that rejected Fn release only, Recall checks whether the keyboard is clear to accept the next gesture. The check uses the current macOS key states, ignores Fn and Caps Lock, and returns only a boolean. Suspending clears the count.

A buffer discard cancels the mark, including when deletion comes from the command line. It advances the earliest accepted input time so a callback from before the discard cannot reopen that range.
