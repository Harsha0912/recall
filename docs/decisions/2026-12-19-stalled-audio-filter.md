# Bound the wait for a live system audio filter

A privacy survey could wait forever for a native filter update. Give each update ten seconds, matching the existing start and stop deadlines. On timeout, drop held samples, close delivery and report the interruption to the recorder. Only the system stream retries. Silence alone never triggers recovery.

Keep the update slot occupied until the driver returns or throws, even after cancellation. A new stream can start with fresh permissions and exclusions. If it needs another update, the existing two-second grace period and recorder backoff apply. A late return may trigger a fresh survey but cannot apply its result to another session or renew meeting consent.

Pause, stop, lock and sleep invalidate the capture generation before either stream starts shutting down. A pending manual survey cannot start a stream with that generation, even after resume. Reject meeting renewals while suspended. Recheck the immediate lock signal and permission after output registration, just before native capture. Close the system audio gate immediately on lock or sleep. A stream belongs to one uninterrupted period. Reject the entire old stream after unlock, including held packets and delayed callbacks whose arrival times appear fresh. Manual starts require call mode applied in the current period and a fresh check of the saved recording control before listing apps. Display sleep alone does not block audio. Only previously buffered manual audio may drain during a stop, lock or sleep. Its authorization ends when the drain finishes, even across a quick unlock. Pause discards it immediately. Recheck permission around each survey and after every successful filter update before allowing delivery.

Check cancellation inside the recorder actor before a delayed retry clears the pending task. A pause, stop or change of consent can cancel that retry while it waits to enter the actor.

The timeout is a trial setting. A stuck driver can still retain one call, and system audio can have gaps during recovery. Generated fixtures cannot establish native resource release or the cause of a separate voice failure.
