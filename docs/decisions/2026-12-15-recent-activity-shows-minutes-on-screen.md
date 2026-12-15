# Show minutes on screen in get_recent_activity for ranges up to 24 hours

Each `get_recent_activity` line showed only when a window was first and last seen. A window seen for 5 minutes at 9:00 and 3 minutes at 17:00 read like 8 hours of work. Rank 38 in the feature ideas asked for the real time.

## What we chose

- Each line now ends with "(N min on screen)", or "(<1 min on screen)" under half a minute. The minutes come from `DayRecap.dwellByWindow`, the same estimate the context note uses since PR 566, with the moments and away stretches of the requested range.
- The rounding and wording live in one helper, `DayRecap.shortOnScreen`, which the context note and the project section now use too, so all three read the same.
- Before estimating time on screen, we trim each moment to the requested range. A one-minute query inside a five-minute visit counts one minute.
- Only ranges of 24 hours or less get the minutes. Longer ranges keep the old lines and header, so a week-long call does not load a week of moments just to label 20 windows.
- The header says "first and last seen, time on screen" when the minutes are there, and the tool description says the minutes come for ranges up to 24h.

## What it costs

- Each call up to 24 hours now loads that range's moments without text and its away stretches. This has not been timed on a large real database.
- Every line is about 18 bytes longer, so a 20-window answer grows by about 360 bytes.
- The REST endpoint still returns JSON with first and last seen only.

## Where to look

- `Sources/RecallServer/RecallQueries+Recent.swift`
- `Sources/RecallServer/DayRecap.swift`
- `Tests/RecallServerTests/RecentActivityNoteTests.swift`
