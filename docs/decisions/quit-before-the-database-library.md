# Quit before the database library shuts down

The app ends its process with `_exit` during `exit`, before SQLCipher's own shutdown runs.

SQLCipher registers a shutdown for `exit` when it starts. It overwrites the memory that protects the encryption key without waiting for other threads. Recall doesn't wait for every user of the database when it quits, so one can still be reading or saving then:

- **A read or a save can crash.** This happened once in real use, in a read, at the end of a quit.
- **A save can also damage the history.** A page can be encrypted with the wrong key and still get a valid checksum in the write-ahead log. The next start accepts that log entry, and reading the page then fails. In the small program below, opening and closing the file also copied the page into the main file for good.

This was reproduced with generated data, SQLCipher 4.20.0 and Recall's database settings. A program saved constantly and quit:

| Program | Quits | Damaged | Last saved row missing | Crashed only |
|---|---:|---:|---:|---:|
| Small C program, without the change | 1,157 | 5 | 14 | 225 |
| The same, with the change | 400 | 0 | 0 | 0 |
| Recall's own database code, without the change | 632 | 8 | 0 | 85 |
| The same, with the change | 497 | 0 | 0 | 0 |

Recall saves less often. At about one save a second, 86 quits of the small program without the change showed no damage. The real risk isn't known.

- **How it works.** `DatabaseLibrary.endProcessBeforeItsShutdown()` starts SQLCipher and then registers a handler. `exit` runs the newest handler first, so this one runs before SQLCipher's. Handlers registered later still run before it. If it can't be registered, the app logs an error and quits as before.
- **What happens to a save in progress.** It's cut off, as in a crash. SQLite drops the unfinished save at the next start and keeps the finished ones. A finished save can be kept although the part of Recall that asked for it never heard back.
- **What is skipped.** Handlers registered before this one, the shutdown code of libraries, and text still waiting to be printed.
- **Only the app does this.** The handler always reports success, and it can't know the status a command wanted to return. `recall server run` and `recall ui --serve` can still crash in a read when they are stopped. They only read then, so they can't damage the history this way.

Waiting for every user of the database was rejected. A cleanup can take minutes, and a new user added later could be forgotten.
