# One top edge and one spacing scale for the Quick Search panel

Search, an opened moment, the Timeline and Settings now share a 60 point header, a 20 point edge and mostly 28 point icon buttons. Every Back button has a 44 point tall target: the arrow, its word and the space around them. The numbers live in `PanelMetrics.swift`.

The pin sits at the right end of that header in every view. The grip capsule is gone. Every part of a header moves the panel, like a Mac title bar, except its controls and the search field. Titles, times, icons and dividers let the mouse through. The 8 point strip at the top still moves it too. It ends where Back begins, so every part of Back works.

In the Timeline, Back fills the whole top-left corner except 4 points at the left and top, which stay free for resizing. The arrow keeps its place and lights up like the other Back buttons, wherever in that corner the pointer is. A click used to miss when it landed just outside the arrow's square, and nothing showed where that square ended. macOS also passed clicks on the see-through tip of each rounded window corner to the app behind, which closed Recall when it wasn't pinned. The window now keeps those clicks.

Settings has one title, the name of the open section. The sidebar holds the way back to Search. A close button sits beside the pin while the panel is pinned, because a click elsewhere does not close it then. Command-W and Escape twice close the panel, and a click elsewhere does when it is not pinned. On the Remote MCP page the sidebar holds Back to AI Apps instead, and Command-W and Escape go back first.

Sidebar icons use equal tiles, so labels share one left edge. A switch and the sentence that explains it are one row. Versions and statuses are name and value rows. Nothing new is behind a disclosure.
