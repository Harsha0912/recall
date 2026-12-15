# List recent pins in the context note and hide them like moments

Pins are windows the person chose to keep, so `get_current_context` now shows them near the top. The Claude-facing database must leave out pins from apps and sites the person hid from Claude, as it already does for moments.

## What we chose

- The note lists up to 3 pins from the last 7 days, newest first, right after the Now line, under the header "Pinned in the last 7 days, newest first, times in ...". Each line is the time, then "App: Title (host)", then the note after a dash. The time is the clock time for a pin made today and the day (for example "Wed Nov 26") for an older one. App, title, host and note are each redacted with `MCPTools.outgoing` and then cut to 60 bytes with `shortLabel`, so a card number or key is masked before the cut can break it into a piece the redactor no longer sees. 3 pins take under about 900 bytes even in the worst case.
- `ShareFilter` matches apps by bundle ID, but pins only kept the app name. App names are not unique and change with the language, so matching on them would not be honest. A new migration adds a nullable `bundle_id` column to `pins`, and `FrontWindowPin` fills it from the front window. The old pins migration is unchanged.
- Pins saved before this migration have no bundle ID. When the filter hides any app, the Claude view leaves those pins out, because it cannot tell whether they came from a hidden app. Pins shipped days ago and few people have any yet, so this costs little and never leaks.
- `RecallDatabase.hiding(_:)` now builds a `PinStore` with the same immutable filter, like `MomentStore`. `PinStore.newest(from:to:limit:)` applies `ShareFilter.hides` in Swift after the fetch. With a filter it fetches up to 100 more rows than the limit and takes the limit after filtering, so hidden pins do not use up a slot. Pins are made by hand with a hotkey, so the range holds a handful of rows. With no filter the limit stays in SQL.
- Trimming: when the note passes 1,300 bytes, the research evidence goes first, then the window and search lines, and only then pins, oldest first. Pins are something the person chose, so they are worth more than a window list that `get_recent_activity` can show in full. The Now line and the other top lines are never trimmed, as before.
- The whole note still goes through `MCPTools.outgoing`, so pin titles and notes are redacted like the rest.

## What it costs

- Pins saved before this change disappear from the Claude view while any app is hidden from Claude. `recall pins` still lists them.
- A pin can repeat the Now line or a window line below. We keep both, because the pin says the person chose it.

## Where to look

- `Sources/RecallServer/RecallQueries+Current.swift`
- `Sources/RecallStorage/PinStore.swift`
- `Sources/RecallStorage/Schema.swift`
- `Sources/RecallStorage/MomentStore+Hidden.swift`
- `Tests/RecallServerTests/PinnedContextTests.swift`
- `Tests/RecallStorageTests/PinStoreTests.swift`
