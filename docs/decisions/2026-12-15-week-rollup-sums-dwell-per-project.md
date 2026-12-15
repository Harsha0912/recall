# Sum the dwell estimate per project to build the week rollup

The week review (rank 22 in the feature ideas) needs minutes per project over seven days. `WeekRollup.make` in `Sources/RecallKit/WeekRollup.swift` takes the week's moments, the away stretches and a `key` closure that names the project of a moment. It runs `DwellEstimator.seconds(for:away:)` once over all the moments, the same way `DayRecap` does, and adds each moment's seconds to its project.

## What we chose

- The rollup reuses the dwell estimate instead of a new clock. Gaps over five minutes count as five minutes, and time away from the Mac counts as zero, so the week agrees with the day recap.
- The project key is a closure. Project names live in RecallServer, and RecallKit cannot import it, so the caller passes the rule in.
- A moment with no key, or an empty key, goes to `unassigned` and is not dropped. The project seconds plus `unassigned` always equal the dwell total for the same input, so a timesheet can show "other" time and still add up.
- Projects with zero seconds are left out, so a project seen only while away does not show as a zero row.
- `ranked` sorts projects by time, longest first, and by name when times tie, so output is stable.

## What it costs

- The caller must load seven days of moments at once. With `withText: false` this should be small, but memory on a real database has not been measured.
- The rollup is in seconds. Rounding to minutes is left to whoever formats it, so rounding cannot break the sum.

## Where to look

- `Sources/RecallKit/WeekRollup.swift`
- `Tests/RecallKitTests/WeekRollupTests.swift`
- `Sources/RecallKit/DwellEstimator.swift` and `Sources/RecallServer/DayRecap.swift` for the shared estimate
