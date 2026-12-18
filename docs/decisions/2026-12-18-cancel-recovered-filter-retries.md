# Cancel a pending retry when the screen filter recovers

FilterSync starts the backoff before it asks each display to update. ScreenCaptureFrameSource schedules the retry after those calls finish. In between the two deadlines, a window event can bring every display up to date. A retry would then read the window list again.

ScreenCaptureFrameSource.swift cancels a pending retry when the filter recovers, including when the original plan becomes valid again. A survey still waiting for the backoff keeps the same task.

When the timer wakes, the source actor checks cancellation before clearing its handle. This keeps an old timer from clearing its replacement. The actor clears the handle before starting a refresh because CoalescingRefresh runs queued surveys in that same task. Cancelling the running task would hide a later survey failure. Once the lookup starts, cancelling the timer can no longer save that work.

FrameFlowTests.swift covers early recovery in recoveringBeforeTheFilterRetryCancelsIt, queued work in aFiredRetryKeepsTheNextSurveyWarning and replacement in aCancelledTimerCannotClearItsReplacement.
