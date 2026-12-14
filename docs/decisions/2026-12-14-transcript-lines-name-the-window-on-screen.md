# Transcript lines name the window that was on screen

`get_transcript` and `GET /v1/transcript` now set `app` and `windowTitle` on a speech line to the window that was on screen when the line started. This lets an assistant link something said to what the user was looking at.

## How a line gets its window

`MomentStore.windowSpans` reads the moments that overlap the lines, from 60 seconds before the first line to the last line. It returns only each moment's start, last seen time, app and window title, never its screen text.

`RecallQueries.withWindows` picks, for each line, the moment whose span contains the line's start. When none does, it takes the latest moment that started before the line, if that moment was last seen at most 60 seconds before it. Otherwise the line gets no window. The 60 seconds covers short gaps between captures without naming a window that was gone long ago.

## Only when it changes

A line carries `app` and `windowTitle` only when its window differs from the line before it. The labels are added before the page is cut, so the first line of a page always has its window when one is known, and the 6 KB page budget counts the labels. Repeating the window on every line would spend tokens on the same text many times in a long talk.

## Cost

One more query per transcript page, on light columns. Read `Sources/RecallServer/RecallQueries.swift`, `Sources/RecallStorage/FilterOptions.swift` and `transcriptNamesTheWindowOnScreenWhenItChanges` in `Tests/RecallServerTests/RESTEndpointTests.swift`.
