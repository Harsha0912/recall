# Read again when a sound program quits

December 23, 2026

To check a call, Recall asks macOS for a list of the programs that use sound, then looks at each one. If a program quits in between, the look fails. Recall counted that as unclear, and one unclear check ends the recording of the others. So any program that quit at the wrong moment could end a long call's notes.

Now Recall reads the whole list once more, right away. If that fails too, the check is unclear, as before.

An unknown program with an open input isn't a failed reading, so it isn't read again and still makes the call unclear. The second reading goes through the same checks as the first. If the first reading fails and such a program closes its input before the second, the call goes on. A check a moment later would have missed that program before, too.

A failed reading was seen once on macOS 26.2, outside a call. The tests use made-up readings.
