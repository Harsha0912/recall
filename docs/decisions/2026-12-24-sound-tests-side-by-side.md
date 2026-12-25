# The sound tests run side by side on one Mac

December 24, 2026. This changes the division in [build once, then test on four Macs](2026-12-24-build-once-and-test-on-four-macs.md).

The sound tests (`RecallAudioTests`) take about 420 seconds one after another, and most of that is waiting. They use made-up sound sources and sleep until a retry or a time limit is due.

- One test Mac runs them as six parts at once, `sound-1` to `sound-6`. Each part is its own process, and inside it one test runs at a time, as before.
- Each sound test needs its process for itself, not the Mac. Every test process has its own temporary folder.
- No other part runs beside them. The part after them starts only when all six have ended, because two of its tests keep every core busy on purpose.
- `scripts/ci.sh serial` still runs the same tests as before, in one process.

## Why they start one after the other

The first real run of this division was red. All six parts started in the same moment, and five ended at once with "database is locked". Before `swift test` runs any test it plans the build, even with `--skip-build`, and locks `.build/build.db` while it does. Another `swift test` waits only five seconds for that lock. On a test Mac that had just unpacked the build, the only part that got through began its tests about 38 seconds after the start.

The trial below didn't show this, because each Mac had already used its build for other tests.

So the next part starts only when the one before it runs its tests, or has ended. `scripts/ci.sh` sees that by the process `swiftpm-testing-helper`, which SwiftPM starts after planning. The log can't tell, because its lines can arrive more than a minute late. SwiftPM lets go of the database before the tests, so all six still run side by side. Nothing is tried a second time.

## Why six

All 897 tests that run one at a time ran on three GitHub Macs, once each way on every Mac. No test failed.

| Sound tests in | Whole step, middle of three | Range |
|---|---:|---:|
| One process | 634 s | 616 to 635 s |
| Three | 366 s | 360 to 373 s |
| Four | 348 s | 327 to 360 s |
| Six | 303 s | 302 to 331 s |

All test processes together took at most 4.3 GB of memory with six and 5.0 GB with four. More than six wasn't tried. The trial divided the sound tests in another way than the letters used now.

## Why still four Macs

With three test Macs one check would take about 1.4 minutes longer. Two checks at once on five Macs would take about 2 minutes longer on average. Three Macs would use about 2 minutes less Mac time for each check. All of that is calculated, not measured.

## What makes it red

`scripts/ci_parts.py` checks the six parts by name like all others. Also red:

- a suite that is divided over several sound or app parts,
- a sound part that ends badly, even if it said that its tests passed,
- a sound part whose tests haven't started after 90 seconds. It is stopped, and the next one starts,
- a sound part that still runs six minutes after the first one started. It is stopped, and on GitHub a sample first shows what it was doing.

`--ignore-lock` lets the six processes use the one finished build at the same time. It's a hidden option of SwiftPM. If a new version drops it, the check turns red.
