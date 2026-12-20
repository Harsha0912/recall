# Choose one or two Fn taps for a context range

The [time marker](2026-12-19-opt-in-context-time-marker.md) keeps Double Tap as the default so an existing user’s single Fn press cannot start a mark unexpectedly. Single Tap uses the same quick standalone press and release. The last release sets each boundary. Changing gestures clears partial input and retires old monitor callbacks. Finish or cancel an open range before changing gestures.

Only the gesture choice goes into app preferences. Verification and test-hook launches skip that preference. The marker starts off on every launch. Both gestures use the existing passive monitors and availability checks. macOS can still act on Fn/Globe, so manual marking remains available.

A key pressed before Fn can overlap the entire tap. The controller counts outstanding key presses while listening, ignoring repeat increments. It reads no text or ordinary key codes. It clears the count when listening is suspended. A buffer discard cancels the mark, including when deletion comes from the command line.
