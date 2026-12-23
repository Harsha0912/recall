# Bound the wait for a live system audio filter

A privacy survey could wait forever for a native filter update. Give each update ten seconds, matching the existing start and stop deadlines. On timeout, drop held samples, close delivery and report the interruption to the recorder. Only the system stream retries. Silence alone never triggers recovery.

Keep the update slot occupied until the driver returns or throws, even after cancellation. A new stream can start with fresh permissions and exclusions. If it needs another update, the existing two-second grace period and recorder backoff apply. A late return may trigger a fresh survey but cannot apply its result to another session or renew meeting consent.

Pause, stop, lock and sleep invalidate the capture generation before either stream starts shutting down. A pending manual survey cannot start a stream with that generation, even after resume. Reject meeting renewals while suspended. Recheck the immediate lock signal and permission after output registration, just before native capture. Close the system audio gate immediately on lock or sleep. A stream belongs to one uninterrupted period. Reject the entire old stream after unlock, including held packets and delayed callbacks whose arrival times appear fresh. Manual starts require call mode applied in the current period and a fresh check of the saved recording control after reset, before listing apps, before and after the browser privacy survey and at native startup. Display sleep alone does not block audio. Recheck permission around each survey and after every successful filter update before allowing delivery.

Only previously buffered manual audio may drain during a stop, lock or sleep. Its authorization ends when the drain finishes, even across a quick unlock. A saved pause revokes the open manual chunk as soon as a survey sees it, even before the recorder receives the change. Ending call mode alone still permits the buffered tail to drain.

Apply the [meeting storage checks](2026-12-19-meeting-audio-storage.md) to manual system audio as well. Check for pause after acquiring the write lock, after inserting the row and before sending it for transcription. If the database stays busy, recheck before keeping a manual recovery record. A pause during commit can still leave a row visible until cleanup. Cleanup can fail, and audio already sent for transcription cannot be recalled.

Check cancellation inside the recorder actor before a delayed retry clears the pending task. A pause, stop or change of consent can cancel that retry while it waits to enter the actor.

The timeout is a trial setting. A stuck driver can still retain one call, and system audio can have gaps during recovery. Generated fixtures cannot establish native resource release or the cause of a separate voice failure.
