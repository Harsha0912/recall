# Rank the windows in the context note by time on screen

The context note (`get_current_context`, `recall context` and the session-start hook) used to list windows and searches together, newest first, and cut the oldest lines to stay under 1,300 bytes. A two-second alt-tab could push out 25 focused minutes. Rank 28 in the feature ideas asks for real time on screen instead.

## What we chose

- The newest window comes first, because it is what the person is looking at now. It stays even when it was on screen for less than 15 seconds.
- The other windows follow, longest on screen first. Windows on screen under 15 seconds are left out.
- Each window line ends with its time on screen, such as `(12 min)`, rounded to whole minutes, or `(<1 min)` below half a minute.
- Searches follow the windows, newest first, as before. The heading says this order.
- Time on screen is the same dwell estimate the day recap uses: `DayRecap.dwellByWindow` over the moments of the last 30 minutes, with time away from the Mac taken out. `currentContext` already loaded those moments and away stretches for the reading topics, so no new query runs.
- The byte cap still cuts lines from the end, so the shortest windows and then the oldest searches go first. The last line now says "more entries left out" instead of "older entries left out".

## What it costs

- A moment that started before the 30 minutes counts with all its time, so a window opened just before the span can show a little more than 30 minutes.
- When the note is full, searches are cut before windows. Before, they were cut by age with the windows.
- Tests that built visits without dwell now pass time on screen, and tests that expected "older entries" now expect "more entries".

## Where to look

- `Sources/RecallServer/RecallQueries+Current.swift`
- `Sources/RecallServer/DayRecap.swift` for `dwellByWindow`
- `Tests/RecallServerTests/CurrentContextTests.swift`
