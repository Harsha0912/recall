# The sound tests run in several processes at once

`scripts/ci.sh serial` ran 897 tests in one process, one after another. About 406 of its 605 seconds on GitHub were sound tests (`RecallAudioTests`).

- **They mostly wait.** Together they took about as long on GitHub's 3-core Mac as on a busy Mac with 18 cores. Most use made-up sound sources and sleep until a retry or a time limit is due.
- **They need their process for themselves, not the Mac.** Each test program has its own temporary folder, named after its process. So the sound tests now run in four processes at once, and inside each one test runs at a time, as before.
- **The others still have the Mac to themselves.** Two of them keep every core busy on purpose, and others check pictures, zooming and updates. They run in one process after the sound tests.

`scripts/serial_parts.py` lists the tests from the finished build and divides the sound tests. A suite is never divided. A new test gets a place by itself. The usual seconds in that file only balance the processes.

The result is red if

- a test is in no part or in two, or a part is empty,
- a process fails, hangs, leaves no result or runs nothing,
- a test didn't run, or ran twice, by name and by count,
- one of the tests named in `scripts/ci.sh` didn't pass.

`SOUND_PROCESSES=1` runs the sound tests in one process again. `--ignore-lock` lets several `swift test` commands use one finished build. It's a hidden option of SwiftPM. If a new version drops it, the check turns red.
