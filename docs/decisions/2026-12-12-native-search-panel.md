# Open search in one native panel

The menu, global shortcut, and welcome window open the same SwiftUI panel. If the panel is already open, Recall brings it forward. The panel reads local records directly so a search never starts the server or changes `server.enabled`.

When the menu bar icon is hidden, reopening a running Recall brings up the welcome window if it is still open or the search panel otherwise. The Recall button in the panel opens the same recording controls and settings as the menu bar icon.

These three earlier decisions change.

- "2026-12-12: Open search… turns the local server on"
- "2026-12-12: A shortcut opens the search page from any app"
- "2026-12-12: The welcome window ends by showing how to search"

We now maintain two search interfaces. Browser users run `recall ui` to get a fresh link. The browser still needs the local server and a one-time ticket.

See `SearchPanelController.swift` for window reuse and keyboard handling, `PanelSearch.swift` and `PanelSearchTests.swift` for local queries, and `SearchPageTicketTests.swift` for browser access.
