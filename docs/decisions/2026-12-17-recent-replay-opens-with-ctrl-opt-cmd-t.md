# Recent replay opens with ctrl+opt+cmd+T, and with Cmd-Option-R inside Quick Search

Recent replay shows the last 30 seconds in the Quick Search panel, apart from any search. This note covers how you get in and out.

## What we chose

- A sixth shortcut, `hotKeys.replay`, with the default `ctrl+opt+cmd+T`. Like the other five, `""` turns it off and another combo moves it.
- Cmd-Option-R is not a global shortcut. As a global shortcut it would take the key from every app: Safari uses it to reload a page from the origin, and Xcode uses it for Run with options. It is also one key away from pause, `ctrl+opt+cmd+R`. Inside the Quick Search panel nothing else uses it, so there Cmd-Option-R opens recent replay and, pressed again, goes back.
- The menu has **Replay Last 30 Seconds**, and the panel header has a replay button. All four ways in open the same view.
- Opening recent replay leaves the search alone. The query, filters, marked rows, the row in focus and the list's scroll position are all there after Escape, the back button or Cmd-Option-R.
- Recent replay needs the history to be open. If access is lost while it shows (lock, sleep, the database closing, or the panel going away), it closes instead of showing a notice.
- Buffered screen frames for the shown window are saved early through the same path the selected Timeline uses. Only frames linked to stored screen moments are saved, never more than an hour back and never later than now, and nothing while recording is paused.

## What it costs

- Someone who already set another shortcut to `ctrl+opt+cmd+T` now gets the "two shortcuts are the same" error naming `hotKeys.replay` when Recall starts. They set `hotKeys.replay` to `""` or another combo.
- Cmd-Option-R works only while the panel is in front.

## Where to look

- `Sources/RecallCore/HotKeySettings.swift`, `Sources/RecallApp/AppDelegate+Actions.swift`
- `Sources/RecallApp/SearchPanelController.swift`, `Sources/RecallApp/TimelineSession.swift`, `Sources/RecallApp/RecentReplay.swift`
