# Limit outstanding system audio filter updates across restarts

A framework update can remain suspended after its session ends. Canceling a task does not establish that the driver has returned. Reserve one update per input until the underlying call succeeds or throws. Stop remains independent of that call. A new stream can start with its own fresh survey.

If a replacement needs a different filter while the reservation is held, discard held audio and refuse new packets. Report the blockage. If the old call returns, survey again and apply the current filter with the normal two-second settling rule. Ignore stale callbacks and do not apply results to another session. Automatic starts validate permission, app identity and the same meeting grant. Lost permission ends only that generation.

After a two-second grace period with no completion, interrupt the affected system stream. The existing recorder owns restart, permission checks and retry delays. A pause or disconnect cancels pending recovery. This keeps the microphone independent. The grace period is a conservative choice for this trial.

A driver that never returns can retain one outstanding call. Repeated new filter changes can cause further gaps, including retry delays up to 60 seconds. The ten-second deadline for a live update is described in [the follow-up decision](2026-12-19-stalled-audio-filter.md). Synthetic tests cannot establish native resource release or identify the cause of another application's microphone failure.
