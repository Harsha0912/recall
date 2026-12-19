# Detach system audio outputs by stream identity

ScreenCaptureKit can reject the screen output after it accepts the audio output. Capture can also fail after Recall installs both callbacks. Either failure used to leave registrations behind. A failed start could also leave the source holding the stream.

`ScreenCaptureAudioSource.swift` passes each new stream to `AudioStreamLifecycle.swift`. Before publication, the start call owns the registrations and undoes each successful addition on failure. After publication, only the caller that detaches that exact stream under the session lock can remove its outputs. Detaching clears callbacks, the resampler, and exclusions together. A removal error leaves the other attempt independent. Recall preserves the original start error.

A stop or cancellation during startup removes the outputs and attempts to stop any start already issued. A driver may need that stop to unblock startup. If the old start later succeeds, Recall stops that same stream again after the first cleanup finishes. Only a late success gets this second attempt. A rejected start without cancellation needs no stop.

The deadline handler detaches callbacks under the session lock and schedules cleanup outside it. The start waits for that work before returning. If the system never responds, the existing source deadline tracks the outstanding call. Removal is best effort. The source does not retry or start a replacement on its own.

`AudioStreamLifecycleTests.swift` uses a fake driver to exercise registration failure, cancellation, delegate errors, repeated stops, and late results after replacement. These tests cover the source's calls to the driver. They cannot confirm when ScreenCaptureKit releases resources.
