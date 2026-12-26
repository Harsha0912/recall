# Delete pins with the same retention and delete-recent rules as screen text

This is the first step of "pins / remember this". It adds a `pins` table and a `recall pins` command that lists pins newest first. A later step adds a hotkey that calls `PinStore.insert`.

## What we chose

- A pin stores only window metadata: the time, the app, the window title, an optional URL and an optional note. It never stores screen text.
- Pins follow normal retention. `RetentionJob` deletes pins older than the text retention days, at the same cutoff as moments and transcripts. There is no "keep forever" flag on a pin.
- `RecallDatabase.deleteRecords`, which "delete recent" and the storage budget use, deletes pins in the same time range as everything else. A pin from a time the user deleted would otherwise show which window they were in.
- The table comes from one new migration at the end of `Schema.migrations`. Old migrations are unchanged.

## What it costs

- A pin the user wants to keep still goes away when its text retention ends. A keep-forever option can come later as its own decision, with its own way to delete it.
- The "text records" number in retention reports covers moments and transcripts only. Since December 24, 2026, the reports count deleted pins beside it. A dry run counts the pins past the text limit, and only says that pins go with the oldest text when the storage limit would delete some.

## Where to look

- `Sources/RecallStorage/PinStore.swift` and the last entry in `Sources/RecallStorage/Schema.swift`
- `Sources/RecallStorage/RecallDatabase+Delete.swift` and `Sources/RecallKit/RetentionJob.swift`
- `Sources/RecallCLI/PinsCommand.swift` and `Sources/RecallKit/PinFormatter.swift`
- Tests: `Tests/RecallStorageTests/PinStoreTests.swift`, `Tests/RecallKitTests/PinFormatterTests.swift` and the pins test in `Tests/RecallKitTests/RetentionJobTests.swift`
