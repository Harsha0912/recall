# Say which reading made a call unclear

December 23, 2026

In two made-up calls on macOS 26.2, the others' sound stopped early. For the second one the log said `call sound ended: unclear`, but not what was unclear.

To check a call, Recall reads the list of sound programs, the call app and the list of power assertions, all of it twice. If one step fails or the two readings differ, the call is unclear. Now the log line names that step, for example `call sound ended: unclear; the call app was not found by its process`. The sentences are fixed and in `MeetingDoubt.swift`. They never name an app, a meeting or a person.

Nothing about what is recorded changes.
