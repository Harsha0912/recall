# Open a Recall window with a Dock icon while it is open

Recall was a menu bar icon, a search panel and a few alerts, so it felt like an extension rather than a Mac app. "Open Recall…" in the menu now opens a window with a sidebar. Its first page, Today, shows the time recorded today, the work sessions and the time per app. Search in the sidebar opens the same native search panel as before.

While the window is open, Recall switches to the `.regular` activation policy, so it gets a Dock icon and shows up in Command-Tab. Closing the window switches back to `.accessory`, so the menu bar app stays out of the Dock the rest of the time. While the window is open Recall also has a small main menu (Quit Recall, Close, Minimize), so Command-Q, Command-W and Command-M work. Closing the window removes the menu again, so while only the menu bar icon and search panel are open, Command-Q does nothing, as before.

Reopening a running Recall, from Finder or by clicking its Dock icon, now brings up this window instead of the search panel. The welcome window still comes first while it is open. This changes the second paragraph of `2026-12-12-native-search-panel.md`, which said reopening opens the search panel.

Today reads only screen moments without their text, plus time away, and reuses `SessionSplitter` and `DwellEstimator`, the same pieces `get_current_context` and the day recap use. It does not go through `RecallQueries`, because those return text for Claude and the window needs numbers and rows. The read runs off the main thread each time the window becomes key, so it is fresh after a pause, a delete or a switch back from another app.

See `HomeWindow.swift`, `HomePage.swift`, `TodayModel.swift`, `TodayOverview.swift`, `TodayView.swift` and `TodayOverviewTests.swift`.
