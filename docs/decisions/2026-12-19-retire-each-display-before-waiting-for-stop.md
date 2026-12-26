# Retire each display before waiting for capture to stop

A display can fail to start after its output has registered. A second display can keep its timer running while the first one takes a long time to stop. Recall now owns each output before awaiting startup and retires the entire group when any startup fails.

Shutdown first disconnects delivery, cancels timers and removes observers. It then requests output removal and capture stop independently for each display. A stalled stop still holds the replacement barrier. Cleanup errors put the error's domain and number in the system log, without window or application information.

Every capture uses a fresh window cache. A survey that finishes after shutdown can update only the old cache. Idle checks, queued window events and delayed retries keep their original capture identity. A second stop caller waits for the same shutdown, which clears the restart barrier before returning.

A pending filter update holds weak references to the other displays. A late result cannot deliver to the next capture. Removing outputs does not guarantee when macOS releases its resources. An isolated hardware check is still needed to measure that.
