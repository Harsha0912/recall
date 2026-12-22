# One top edge and one spacing scale for the Quick Search panel

Search, an opened moment, the Timeline and Settings now share a 60 point header, a 20 point edge and 28 point icon buttons. The numbers live in `PanelMetrics.swift`.

The pin sits at the right end of that header in every view. The grip capsule is gone. Any empty part of a header moves the panel, like a Mac title bar. The full-width 12 point strip at the top still moves it too, so nothing about dragging got smaller.
