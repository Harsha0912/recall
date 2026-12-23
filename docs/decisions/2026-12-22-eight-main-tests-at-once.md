# At most eight main tests run at once

About 3,700 main tests used to start together on GitHub's 3-core Macs. Most reported over a minute, mostly spent waiting for a turn. A few failed while the app was fine, because a time limit inside the test ran out.

`scripts/ci.sh main` now sets `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=8`. The other test groups don't change. A test's time limit starts only once the test has its turn.

**Nobody has shown yet that this means fewer failed checks on GitHub.** The first five runs on `main` are to be compared with the five before. If it doesn't help or costs more than 30 seconds, it comes out again.

Measured at `63401c8e7` on 12 cloud Macs with 6 cores and Swift 6.4.2. Six endless programs kept each Mac busy. Each ran the main tests with no limit, 32, 16 and 8:

| At once | Test cases over 10 seconds, middle run | Longest case, middle run | Compared with no limit on the same Mac, middle (range) |
|---|---:|---:|---:|
| No limit | 92.5 | 34.7 s | |
| 32 | 21 | 26.9 s | +14 s (-30 to +36) |
| 16 | 15 | 24.6 s | +22 s (-2 to +64) |
| 8 | 4.5 | 18.6 s | +15 s (-7 to +67) |

A run took about 405 seconds without a limit. The same 3,700 tests ran each time and all 48 runs passed.

- The case times cover only tests with arguments. Swift Testing doesn't record when other tests start.
- Swift 6.4.2 ran one test module after another on these Macs. GitHub uses 6.3.3 and starts all modules together, so the numbers there will differ. The code that applies the limit is the same in both.
- Tests that mostly sleep now hold one of only eight turns, so the main tests could take longer on GitHub.
- The setting is marked experimental. If a new Swift version drops it, the tests still run, without a limit.
