# Keep the last Timeline picture while scrubbing

Every step on the Timeline cleared the picture, showed a spinner and then drew the next one, so scrubbing flashed.

The last saved picture now stays until the next one is ready. It keeps its own time label, is not described to VoiceOver as the current frame, and is not kept when the new place has no picture, when access ends, or when its moment or recording has been deleted or has left the Timeline. That is checked again four times a second while the next picture loads. A spinner appears after 250 ms. Local-only pictures are never held.

The track also names the app in each part, shows clock times before you zoom, and shows the time and app under the pointer. A screen moment with no saved picture is hatched, like speech with no saved audio.

This replaces "a change of frame clears the picture at once" in [Timeline plays only the selected moments](2026-12-17-timeline-plays-only-the-selected-moments.md). The Timeline opened from chosen results still plays only those.

See TimelineFlowTests.
