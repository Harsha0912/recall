# Save buffered frames when a marked range is copied

Double-Fn and the manual controls copy a time range before the recorder may have closed its current segment. An immediate lookup can miss frames in that segment.

After a successful copy, Recall requests an early save for the original start and end times if screen image sharing, visual recording and a video trial are on. The recorder saves entire overlapping video segments. A queued save or retry can include frames after the end as well as before the start. A later pause leaves already saved segments in the library. The requested interval stays unchanged. The clipboard still contains only the same time command. The request captures no new frames and sends nothing.

The recorder rechecks the request before queued work and retries. An inactive recording, a changed source or sharing session, or a buffer discard invalidates the request. Cancelling a later mark leaves earlier copies alone. Once a local save has started, the usual pause and deletion rules apply. A successful copy does not guarantee that images are ready.
