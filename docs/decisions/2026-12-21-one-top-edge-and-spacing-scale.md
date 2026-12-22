# One top edge and one spacing scale for the Quick Search panel

Search, an opened moment, the Timeline and Settings now share a 60 point header, a 20 point edge and mostly 28 point icon buttons. Timeline Back keeps its larger 44 point target. The numbers live in `PanelMetrics.swift`.

The pin sits at the right end of that header in every view. The grip capsule is gone. Every part of a header moves the panel, like a Mac title bar, except its controls and the search field. Titles, times, icons and dividers let the mouse through. The 12 point strip at the top still moves it too. On the Timeline that strip starts after Back, so every part of Back works.
