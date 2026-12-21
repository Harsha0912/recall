# Keep Settings in the Quick Search panel

Search and Settings share one movable, resizable panel and one pin. Opening Settings first waits to mount Search until you ask for it. From an existing search, keep the results and any open detail or timeline mounted so returning preserves the scroll position and selection.

Keeping the search mounted costs memory while Settings is open. Hide it from interaction and accessibility, pause playback and let Settings handle its own keys. Suspend Replay refreshes and early-save requests until the timeline is visible again. On return, request the current Replay window or selected timeline again because a pending request may have been cancelled. Recheck the session and access before retrying. Restart the bounded watch for recent frames so a late save appears even after a long visit to Settings. A pinned panel yields to setup windows and floats again when you return or switch apps. Escape cancels shortcut entry first, then returns to Search. Closing the panel clears both views and the pin. The same dismissal rules apply on lock, sleep and loss of access.

See SearchPanelController.swift, SearchPanelView.swift, SearchPanelModel.swift, TimelinePlayerModel.swift, ViewerSettingsTests.swift and TimelineRecentTests.swift.
