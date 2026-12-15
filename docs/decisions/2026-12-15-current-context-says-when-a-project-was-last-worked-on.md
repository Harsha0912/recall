# Say when a project was last worked on when get_current_context gets a cwd

Rank 34 in the feature ideas: opening Claude Code in repo A should brief Claude on repo A, not on whatever else was on screen. This first change (Plane RECAL-142) adds an optional `cwd` argument to the `get_current_context` tool. A second change will make the SessionStart hook read `cwd` from its stdin and pass it on.

## What we chose

- `cwd` is read with `parameters.projectNames("cwd")`, the same rule as the `cwd` filter on `search` and `get_recent_activity`: the repository folder name and the `origin` remote name. A moment belongs to the project by `WeekReview.key`, the rule the `week` prompt uses: its window title or URL contains one of the names, ignoring case.
- With `cwd`, the note gets a "Last time in this project" section after the work session lines. Its first line gives the day of the newest moment that names the project and the start and end of the `SessionSplitter` session that holds it, without the session's name, which the top windows already say better (the sessions of that day only, so a week of moments is never split). Its second line lists the 3 windows that name the project and were on screen longest in the last 7 days, using `DwellEstimator.seconds` over all 7 days of moments with away stretches removed, so a window's time ends when the next window comes up, even if that window is about something else.
- When no moment in 7 days names the project, nothing is added: no empty heading and no "nothing found" line.
- Without `cwd` the note is the same as before, and the hook, the `now` prompt, the context resource and `recall context` are unchanged.
- Moments are read from the queries' own database, which the MCP server opens with the hide-from-Claude filter, so a hidden app or site never names a project window or the last session. Every name goes through `MCPTools.outgoing` and is cut to 60 bytes before the size is measured, and the whole note goes through `MCPTools.outgoing` again at the end.
- The tool's schema gets one short `cwd` description and its description is unchanged, to keep the tools list small.

## How it fits in 1,300 bytes

The section is at most two lines of about 140 and 260 bytes, since each name is cut to 60 bytes. When the note is too long, the order of trimming is:

1. pages read after topics (as before),
2. the 30-minute window and search lines, oldest first (as before),
3. the project's top windows, third first,
4. the last error line (as before),
5. pins (as before),
6. the "Last time in this project" line itself.

The caller passed `cwd` to ask about this project, so its section outranks the generic last 30 minutes, which `get_recent_activity` can still list. It yields to the error line and pins because those were the most specific signals before this change, and a pin is something the user chose to keep. The last-session line goes last because without it the section says nothing.

## What it costs

- A call with `cwd` reads 7 days of moments without text. Time and memory on a large real database have not been measured.
- Matching by title and URL misses work on the project whose windows do not name it, as in the `week` prompt.
- The last session is the one that holds the newest matching moment, so if the project is on screen now, that is the current session.

## Where to look

- `Sources/RecallServer/RecallQueries+Current.swift` (`projectNote`, `projectLines`, and the trim loop in `currentContext`)
- `Sources/RecallServer/MCP/MCPTools.swift`
- `Tests/RecallServerTests/ProjectContextTests.swift`
