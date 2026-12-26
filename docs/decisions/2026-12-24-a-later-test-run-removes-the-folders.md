# A later test run removes the folders of ended runs

Each test run keeps its temporary files in one folder, `recall-test-run-<process number>`. It used to remove that folder while the test program ended, which took about 6 seconds on GitHub's Macs.

By then SQLCipher had probably shut down already, because `exit` runs the newest handler first. Some tests leave work behind that still uses the database, and that work can crash after the shutdown, see [quit before the database library shuts down](2026-12-23-quit-before-the-database-library.md). On December 24, 2026, a run crashed about 5 seconds after all 4,489 tests had passed, probably for this reason.

- A run no longer removes its own folder. The next run that needs a folder starts removing those of ended runs in the same place, as it already did for runs that crashed. It does that beside the tests, so none of them waits for it. If it ends first, a later run continues.
- So the folders of the last run stay until the next one. They hold only generated data.

Rejected: removing them in a separate program at the end. It would add a process that nobody watches, to save the space of one run.

**Not proven:** the crash wasn't reproduced. The evidence is the longer time before the test program ended, and a crash during that time or right after it. Work left behind can still crash in the short exit that remains.
