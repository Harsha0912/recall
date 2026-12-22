# Show meeting notes times in the reader's time zone

The meeting notes window showed raw UTC stamps. The meeting range and each transcript line now use the reader's own time zone and clock style. Copied text and the quotes in the draft keep exact UTC stamps, so a pasted note still points to one moment.

See `Sources/RecallApp/MeetingNotes.swift` and `Tests/RecallAppTests/MeetingNotesTests.swift`.
