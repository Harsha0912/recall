# One top edge and one spacing scale for the Quick Search panel

Search, an opened moment, the Timeline and Settings now share a 60 point header, a 20 point edge and 28 point icon buttons. The numbers live in `PanelMetrics.swift`.

The pin sits at the right end of that header in every view. The grip capsule is gone. Any empty part of a header moves the panel, like a Mac title bar. The full-width 12 point strip at the top still moves it too, so nothing about dragging got smaller.

Settings has one title, the name of the open section. The sidebar holds the way back to Search. The separate close button is gone. Command-W, a click elsewhere and Escape twice still close the panel.

Sidebar icons use equal tiles, so labels share one left edge. A switch and the sentence that explains it are one row. Versions and statuses are name and value rows. Nothing is behind a disclosure.
