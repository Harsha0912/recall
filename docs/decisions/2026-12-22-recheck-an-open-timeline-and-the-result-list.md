# Recheck an open timeline and the result list

A timeline and the result list stay open while cleanup runs, so both check that what they show is still saved.

## Decision

While a timeline is open, `TimelinePlayerModel.removeGone` asks every two seconds whether what it shows is still saved. It looks up all rows in one read, and also the picture in use and the sound that is loaded. A picture is checked by its own saved frame, because a delete can remove a video and keep the page it belongs to. If everything is there, nothing is redrawn.

If something is gone, the timeline is built again from what is left. It keeps its place when that part still exists. Otherwise it moves to the next part that does. Playback stops only when it was in a deleted part, or its place no longer exists. The list says that a chosen moment is no longer available, or that it changed, and says so once for each track in a timeline opened around one moment. Replay reads its window again and leaves the gap empty.

If the timeline cannot be built again after something is gone, it closes its content and says that Recall couldn't load it. Replay says that it can't show the timeline right now.

`SearchPanelModel.watchRows` does the same for the result list. It removes rows that are gone and keeps the chosen row chosen. It waits while a timeline or an opened result covers the list, because a change in the marked rows would close the timeline, and checks as soon as the list is back.

The timeline and the list show hidden apps to the person at the Mac on purpose, so hide rules do not change them. Local-only pictures follow the hide rules, as before.

## Consequences

- Deleted content can stay on screen for about two and a half seconds.
- If a lookup fails, the timeline and the list keep what they have and try again.
- When a list row stands for several copies of a page and its own copy is deleted, the other copies are missing until the next search.
- Copy does nothing while a timeline is open.

Tests: `OpenTimelineCleanupTests.swift` and `SearchRulesKeepChangingTests.swift`.
