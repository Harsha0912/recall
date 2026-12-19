# Open a moment over the search list instead of replacing it

Going Back from a moment used to rebuild the Quick Search header, menus, scroll view and every visible row. With a long list that rebuild was the slowest part of returning to results.

## Decision

`SearchPanelView` always keeps the search list in place. When a moment or a timeline is open, the list stays underneath at zero opacity, disabled, out of hit testing and hidden from accessibility, and the moment is drawn above it. This is the same treatment the timeline already had. Back reveals the same list with its scroll position, cursor and marks, so nothing is rebuilt.

While the list is covered, the search field gives up keyboard focus, so typing and Command-V cannot edit a hidden query. Back and closing the timeline already return focus to the field. The field is never refocused while something covers it.

The AppKit results view rejects hits, selection and presses on hidden rows, including actions a screen reader obtained earlier. While covered, the separate paging button is hidden, retries are ignored and an unfinished drag releases its pointer state. A layout notification tells accessibility clients to refresh their view of the panel.

The view change is in `Sources/RecallApp/SearchPanelView.swift`. `Tests/RecallAppTests/SearchDetailReturnTests.swift` checks that Back returns to the same list, scroll, cursor, marks and focus, that the covered list takes no pointer input, and that a search changed behind a moment shows its own rows from the top. It also has an opt-in timing check over 400 rows, `RECALL_PANEL_BACK_TIMING=1`.

## Tradeoffs

- The list stays in memory while a moment is open. Its existing row views can also stay allocated until the list changes.
- Paging that was already running keeps running under a moment, as it does under the timeline.
- No animation was added, so Reduce Motion and text size behave as before.
