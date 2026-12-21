# Keep Settings in the Quick Search panel

Search and Settings share one movable, resizable panel and one pin. Opening Settings first waits to mount Search until you ask for it. From an existing search, keep the results and any open detail or timeline mounted so returning preserves the scroll position and selection.

Keeping the search mounted costs memory while Settings is open. Hide it from interaction and accessibility, pause playback and let Settings handle its own keys. Escape cancels shortcut entry first, then returns to Search. Closing the panel clears both views and the pin. The same dismissal rules apply on lock, sleep and loss of access.

See SearchPanelController.swift, SearchPanelView.swift, SearchPanelModel.swift and ViewerSettingsTests.swift.
