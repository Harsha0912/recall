# The first search reads the history file ahead

December 22, 2026

A search by meaning compares the question with every stored vector. When the history isn't in the Mac's memory yet, those pages are read one at a time from all over the file, and that was most of the wait for the first search.

- When such a search starts, a second thread reads the file from start to end in 1 MB blocks. The search finds its pages already in memory. The results don't change.
- The thread reads the encrypted file and decrypts nothing. Recall keeps nothing: the pages stay in the Mac's file memory, which macOS takes back when apps need it.
- It goes through SQLite's own file handle. Opening and closing the file directly would drop SQLite's locks for the whole app, and another program could then damage the history.
- It tries 32 small reads first. If most are fast, the history is already in memory and nothing more is read. It checks at most once a minute.
- It skips a file larger than an eighth of the Mac's memory, so a big history doesn't push out what other apps use.
- Several helpers that read the vectors through SQLite were slower than one plain reader, and each needed its own connection.
