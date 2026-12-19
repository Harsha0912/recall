# Detach system audio outputs by stream identity

ScreenCaptureKit can reject the screen output after it accepts the audio output. Capture can also fail after Recall installs both callbacks. Either failure used to leave registrations behind. A failed start could also leave the source holding the stream.

`ScreenCaptureAudioSource.swift` passes each new stream to `AudioStreamLifecycle.swift`. Before publication, the start call owns the registrations and undoes each successful addition on failure. After publication, only the caller that detaches that exact stream under the session lock can remove its outputs. Detaching clears callbacks, the resampler, and exclusions together. A removal error leaves the other attempt independent. Recall preserves the original start error.

A stop during startup removes the outputs immediately. The start call owns the single stop attempt if capture later succeeds. A failed start needs no stop. Cancellation can run inside the deadline handler, so it moves removal off that handler and the original start waits for that work before returning. No call holds the session lock across a framework operation or an await.

This trades an early stop attempt for waiting on the original start. If ScreenCaptureKit never returns, the existing source deadline still tracks that outstanding call. Removal is best effort. The source does not retry or start a replacement on its own.

`AudioStreamLifecycleTests.swift` uses a fake driver to exercise registration failure, cancellation, delegate errors, repeated stops, and late results after replacement. These tests cover the source's calls to the driver. They cannot confirm when ScreenCaptureKit releases resources.
