# Show time per project and one line per day in the week prompt

The `week` MCP prompt (rank 22 in the feature ideas) gives the assistant a week review to draft from: minutes on screen per project over the last 7 days, then one short line per day. It builds on `WeekRollup.make` from the earlier decision `2026-12-15-week-rollup-sums-dwell-per-project.md`.

## What we chose

- The week is the 7 calendar days that end today, in the user's time zone. Days are listed oldest first so the review reads in order.
- Moments are loaded once with `withText: false`, with the away stretches for the same range. Screen text never reaches the prompt.
- A project is named by the same rule as the `cwd` filter on `search` and `get_recent_activity`: `ProjectNames.names(for:)` turns a working directory into the folder name and the Git remote name, and a moment belongs to the project if its window title or URL contains one of them, ignoring case. The first folder that matches wins.
- Recall has no list of the user's projects, so the prompt takes an optional `folders` argument: working directories separated by commas or new lines, up to 10. Without it all time is listed as No project, and the review says so, instead of guessing projects from app names.
- Projects are listed longest first, ties by name, with No project last and then the total. Minutes are rounded only when shown, with the same `DayRecap.onScreen` wording as the day recap.
- Each day line gives the time on screen and the top 3 apps, with the same dwell estimate as the day recap.

## How the size is capped

The standup prompt has no byte cap of its own. It is bounded by counts: `DayRecap` shows at most 8 apps and 8 windows, and `DayRecap.oneLine` cuts each name at 80 characters. The week prompt uses the same approach: at most `DayRecap.appLimit` (8) projects, with the rest folded into one "N more projects" line, 3 apps per day, 7 days and names cut by `oneLine`. With 80-character names that is about 3 KB at most, and a usual week is well under 2 KB.

## What it costs

- Matching by title and URL misses time on a project whose windows do not name it, such as a chat about it. That time shows as No project.
- The day lines estimate dwell per day, so a gap across midnight counts toward the week total but not toward either day line. The difference is at most 5 minutes a day.
- Load time and memory for 7 days of moments on a real database have not been measured.

## Where to look

- `Sources/RecallServer/WeekReview.swift`
- `Sources/RecallServer/RecallQueries+Week.swift`
- `Sources/RecallServer/MCP/MCPTools+Prompts.swift` and `Sources/RecallServer/MCP/MCPServer.swift`
- `Tests/RecallServerTests/WeekReviewTests.swift` and `theWeekPromptSplitsTodaysTimeByTheFoldersGiven` in `Tests/RecallServerTests/MCPTests.swift`
