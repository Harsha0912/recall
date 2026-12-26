# Guard the range a movie in memory is asked for

In three places, Recall gets a picture from encrypted video by giving macOS the decrypted movie from memory. macOS asks for a place and a length. Two of the three added them without checking for a result too large for the number, which stops the program. The one for image sharing had the check. This crash is possible, never seen.

All three now ask `MemoryMovieFrame.bytes(from:current:length:toEnd:of:)` in `Sources/RecallScreen/MemoryMovieFrame.swift` which bytes to give. When place and length together are too large, it reads to the end of the movie, as image sharing already did. A start outside the movie is refused, as before. Every other request gets the same bytes as before.

## What it costs

The three readers still have their own copies of the code around it. Joining them is a later change.

## Tests

`Tests/RecallScreenTests/MemoryMovieRangeTests.swift` checks the function with numbers only. It doesn't send such a request through the readers themselves. In the old code of the two readers, the largest length at place 1 stops the program, also when macOS asks for everything to the end. The same length at place 0 doesn't, and neither do the places outside the movie that it refused first.
