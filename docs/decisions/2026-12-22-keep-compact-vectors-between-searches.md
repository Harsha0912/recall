# Keep compact vectors in memory for a minute after a search

Every letter typed in Search compared the query with every stored vector, read and decrypted from the database each time. `KeptVectors` now keeps a small copy of them in memory: one byte per number instead of two, and how far each copy is from the real vector.

- **Same results.** The copies only rule out vectors that can't reach the results, using that distance as a safety margin. The ones left are read from the database and scored as before. If more than 4,000 are left, search scans as before.
- **Which searches.** Only Recall's own searches with no app, speaker, time or sharing filter. A search for an AI app, or with hidden apps or sites, never uses the copies.
- **Only the smaller model,** which Macs with less memory use. The bigger model's vectors are closer together, so far more of them had to be read again. In a test with 90 days of generated history the first search got slower, and so did typing a common word.
- **The first search** has to fill them, so it takes about as long as a scan.

## Nothing deleted comes back

- The database counts every delete of a moment, speech or vector, and SQLite counts every rewrite of the file. Both counts are read before and after the copies are used. If either changed, the copies are dropped and the search scans the database.
- The copies hold numbers and row ids, no text. Results are always read from the database.
- They go before and after a delete from the menu, when a delete request arrives, after the daily cleanup, when the Mac locks, sleeps or switches user, and a minute after the last search. The remembered menu lines from earlier searches go at the same moments, except after the minute.
- Once Recall starts to quit, none are kept again until it's opened again.
- `recall delete` does the deleting in its own process, after its request arrived. A search in between can fill the copies again. That delete, or one because the disk is full, doesn't drop them at once. The next search sees the count. Without one, the vectors go after the minute, and the menu lines stay until the daily cleanup, a lock, sleep, a user switch or quitting. They're never shown.

## Recordings of Recall's own windows

The copies don't know which app a vector came from. So a search takes a quarter more moments than it wants, plus 10, and drops those recordings. If too few are left, it scans as before.

## Memory

- About 50 MB for 90 days with the smaller model. The limit is 64 MB, which includes the numbers each search works out. Beyond it, search scans as before.
- The space is set aside at its final size, with room for about a thousand new vectors. When that's used up, the copies are counted and filled again, or dropped if they no longer fit. They never grow past what was set aside.
- When macOS says memory is short, they're dropped at once and not filled again until it isn't.
