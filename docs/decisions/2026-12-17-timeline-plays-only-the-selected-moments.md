# The search panel timeline plays only the selected moments

The search panel can now open a timeline for one or more search results. It lays the selected moments out in recorded order, shows the screen next to separate microphone and system audio tracks, and plays them back. This note says what the timeline is allowed to show, because it is easy to make a player that shows more than the user picked.

## What we chose

- A selected result is a record, named by its source and id: a screen moment by `Moment.id`, a transcript by its stream and row id. A transcript without a stored id cannot be played.
- Each record has a half-open period. A transcript covers `startedAt ..< endedAt`. A screen moment covers `timestamp ..< updatedAt`, or the single instant `timestamp` when it was never updated. The timeline never widens a period. The moment detail view still shows frames from two minutes either side, and the timeline does not copy that.
- Periods that overlap or touch form one stretch. Stretches are drawn in recorded order with a hatched marker between them that says how much time was skipped. The playhead moves over the stretches only, so nothing between them is shown or played. An instant that sits exactly at the end of a stretch, with nothing else starting there, gets its own stretch so it can still be reached.
- An instant gets two seconds on the timeline so it can be seen. The recorded clock does not move during them.
- Before anything is shown, each record is read again and compared with the search result. A record that was deleted or hidden, or that differs in any field, is left out and listed as not shown, with no text. The same check runs again on every press of play and each time playback reaches a new stretch.
- Sound and words come only from selected transcripts. Each clip is cut in memory to the transcript's own period inside its own audio file, with `MomentDetailTimeline.audioRange` and `BoundedAudio.clip`, the same rule and code as the detail view. The timeline opens muted every time. Play, by button or key, moves the playhead, frames and captions with no sound: no clip is read, no audio player is made and `PreviewAudioGate` is not touched, so recording carries on. Sound starts only after the user presses the sound button (or M) and then Play Sound in a warning inside the timeline that says incoming audio is not recorded while it plays. Cancel keeps it muted. Sound then goes through `PreviewAudioGate`, so recording pauses only while it plays. Muting again, Back, Escape, closing the panel or losing access stops it and clears the choice. Nothing is saved, so reopening starts muted. A reload after a changed record keeps the choice for that open timeline. The warning is drawn in the timeline, not as an alert, because an alert takes key focus and the panel closes when it loses key.
- Frames for a selected screen moment are the frames the store links to that moment row. For an instant that is the last linked frame before it, or the first one after it when there is none. A selected transcript brings its sound and words only. Frames captured during it belong to other moments, so they are shown only when that screen moment is selected too. A frame with no linked moment is not shown. Every frame is decoded by `MomentMovieReader`, which checks the frame, its video file and its moment before and after decoding.
- A change of frame clears the picture at once, and the next frame is shown only if it is still the one the playhead asks for. While paused, decoding waits 65 ms so a fast drag does not decode every frame it passes. While playing it starts at once.
- Closing the timeline, closing the panel, or losing access (away, asleep, database closed) stops sound and clears frames, text and clips.
- While the timeline is open over the result list, the list stays in place underneath, hidden and disabled. Going back does not rebuild it, so the query, the scroll position and the selection are as they were.

## What it costs

- The newest moment on screen keeps growing, so it often differs from its search result a few seconds later and is then listed as changed. Searching again fixes it.
- A transcript whose audio file was deleted after the search also counts as changed, because the store clears its audio link. A fresh search shows it with its words and no sound.
- A stretch shows one display: the one with the most frames in that stretch.
- A short moment next to a long one is drawn very narrow. Expanding the panel helps, and there is no zoom yet.
- Media files are encrypted whole, so the player reads and decrypts the whole audio or video file that holds a selected moment, as the detail view does. Only the selected part is kept, shown or played.
- Opening a moment whose file was moved to Google Drive restores that file first, as the detail view does.
- While the timeline is open it takes the plain keys, so Space and Return do not press a button that has keyboard focus.
- Playback keeps time with a clock and starts each clip at the matching offset. It does not correct drift inside a clip, which is fine for transcript-length clips.
- The picture is the last selected frame captured at or before the playhead, or the first selected frame when the playhead is still ahead of it. It can be a few seconds away from the playhead, so its capture time is shown on the picture.

## Where to look

- `Sources/RecallApp/TimelineSelection.swift` for identity, periods, stretches and layout.
- `Sources/RecallApp/TimelineEvidence.swift` for the revision check and which frames and audio belong to a selection.
- `Sources/RecallApp/TimelineSound.swift` and `Sources/RecallApp/TimelinePlayerModel.swift` for clips, playback, seeking and teardown.
- `Sources/RecallApp/MomentTimeline.swift`, `Sources/RecallApp/MomentTimelineTracks.swift` and `Sources/RecallApp/TimelineSession.swift` for the view, the tracks, the keys and the expanded size.
- `Tests/RecallAppTests/TimelineSelectionTests.swift`, `TimelineEvidenceTests.swift`, `TimelinePlayerTests.swift` and `TimelinePanelTests.swift`.
