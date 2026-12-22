# Explain when the time marker is ready

The [time marker](2026-12-19-opt-in-context-time-marker.md) can be unavailable while Recall records. Settings shows **Resume Recording** only for a recording pause. Startup, recording errors, and uncertain sessions have separate guidance.

The marker uses the same session check as before. An awake display and the current console user are required. If macOS omits the lock flag, the existing lock check must already trust that signal on this build. Until then, Settings suggests checking again after a normal lock and unlock with Recall open. Reading the reason never changes calibration.

When keyboard monitoring fails, **Start Marking** still works. **Retry Double-Fn** checks eligibility again and discards callbacks from earlier attempts. Installing both monitors cannot guarantee that macOS delivers Fn events. Manual controls remain available throughout a mark.

A mark that is still open [goes on after a restart](2026-12-22-marking-goes-on-after-a-restart.md). Finishing copies a command with two timestamps and sends nothing. With screen image sharing and a video trial on, copying can [save overlapping video segments](2026-12-19-save-marked-frames.md), including frames outside the interval. Pausing later keeps those segments.
