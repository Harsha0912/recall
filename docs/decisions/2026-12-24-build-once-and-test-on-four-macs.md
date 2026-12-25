# Build once, then test on four Macs

December 24, 2026. This replaces the two Macs in [split-ci-checks.md](split-ci-checks.md).

Two Macs each built the same code and then ran their part of the tests. The build was the longest step on one of them, and one Mac always waited for the other. In the middle of 20 passing checks that took 25 minutes and 45 Mac minutes.

- `build` builds once, packs `.build` and hands it to four test Macs. A trial showed that a build from one GitHub Mac runs on others. All 7,341 tests ran there.
- `quick` has its own Mac, so the quick checks don't delay the build.
- `build-lint-test` stays the one result to look at. It is red if any part failed, was cancelled, was skipped when it shouldn't be, or tested different files.
- `scripts/ci.sh` still holds the test groups. `division` in it says which Mac runs what. The app and sound tests are divided by the first letters of their suite, or of the test if it has no suite. So a suite stays together, and a new one always has a place. Only the eight `timelineZoom…` tests are picked by name. The letters come from measured times.
- Tests that run one at a time still do, and no other part runs beside them. Only the sound tests run as [six parts side by side](2026-12-24-sound-tests-side-by-side.md).

## Every test runs exactly once

`scripts/ci_parts.py` compares names, not only numbers, because one missing and one double test cancel out in a number.

- Before the tests, the list from the finished build must fit the division: no test in no part or in two, no empty part, and each group the same as `scripts/ci.sh main`, `serial`, `legacy` and `app` would run. Every result that has to be there by name is looked for on exactly one Mac.
- Each Mac compares the tests that ran with its part of the list.
- At the end, all Macs together must have run the whole list.
- A test Mac stops if its files, folder, architecture, Xcode or Swift differ from the build's, or the first number of its macOS version. Any other difference in macOS is only a notice.

If two targets have a test with the same name, Swift's list adds the file and line to both. That is taken off again only in exactly that case. Two tests with one name in the same target are red.

## Why a stranger's pull request can't change what `main` uses

- The build is an artifact of its own run. The test Macs take it from the run they belong to, and nothing in the workflow asks for another run's build.
- `main` and release branches always make their own build. They never take one from a pull request.
- Only `package` saves the build folder for later runs, and only on `main`. GitHub keeps what a pull request saves away from `main`.
- `main` can rely on a pull request's result, never on its build, and only if the files are the same. [skip-tests-main-already-passed.md](skip-tests-main-already-passed.md) has the rules.

A pull request can change its own workflow, so it can change its own build and its own result, as before. That's what the review before merging is for.

## Costs

- A check asks for Macs twice, first two and then four. On a busy day it can wait twice.
- "Re-run failed jobs" repeats only the test Mac that failed. After a day the build, the list of tests and the results of the other Macs are gone, and only "Re-run all jobs" works.
- While GitHub rolls out a new Mac image, it hands out old and new ones side by side, sometimes for hours. A different macOS update doesn't matter, but a different Xcode or Swift makes the check red, and it has to be run again.
