# Selected replay follows each moment's display

This changes the one-display rule in [the original timeline decision](2026-12-17-timeline-plays-only-the-selected-moments.md). When two selected moments touch, they share a stretch. Picking one display for the whole stretch could hide one window or show the next window while the earlier text was still on screen.

Pick the display with the most frames for each selected moment. Keep the lower display number on ties. Wait for the moment to start before showing its frames, even when a saved frame links to the moment just before it starts. Once a moment starts, it can still show its own first frame before the playhead reaches that frame. At the end of playback the final moment keeps its picture.

A stretch can now switch displays. It can show a gap while the next window has yet to start. We keep the moment's start time with each frame using the rows that replay already reads. Capture and the recording clock stay the same.

See `TimelineEvidence.swift`, `TimelineEvidenceTests.swift` and `TimelineFrameStageTests.swift` for display changes, seeking across a speech overlap and late frames after an edit.
