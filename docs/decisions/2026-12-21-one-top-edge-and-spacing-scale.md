# One top edge and one spacing scale for the Quick Search panel

Search, an opened moment, the Timeline and Settings now share a 60 point header, a 20 point edge and mostly 28 point icon buttons. Timeline Back keeps its larger 44 point target. The numbers live in `PanelMetrics.swift`.

The pin sits at the right end of that header in every view. The grip capsule is gone. Any empty part of a header moves the panel, like a Mac title bar. The 12 point strip at the top still moves it too. On the Timeline that strip starts after Back, so every part of Back works.

Settings has one title, the name of the open section. The sidebar holds the way back to Search. A close button sits beside the pin while the panel is pinned, because a click elsewhere does not close it then. Command-W and Escape twice close the panel, and a click elsewhere does when it is not pinned. On the Remote MCP page the sidebar holds Back to AI Apps instead, and Command-W and Escape go back first.

Sidebar icons use equal tiles, so labels share one left edge. A switch and the sentence that explains it are one row. Versions and statuses are name and value rows. Nothing new is behind a disclosure.
