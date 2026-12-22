# CI runs on two Macs with one result

December 21, 2026

One check took about 18 minutes, and almost all of it was one step: a build, then four test groups in a row.

- Two jobs each build and run part of the tests. A third job would save about a minute, because the one-at-a-time tests alone take five to six, and it would make several waiting pull requests slower. GitHub runs five macOS jobs at once. Since December 22 a third job builds the app instead, beside the tests: see `build-the-app-on-pull-requests.md`.
- `build-lint-test` stays the one result to look at. It always runs, and it is red if any part failed, was cancelled, was skipped when it shouldn't be, or tested different files.
- `scripts/ci.sh` is the only place that lists the test groups, so tools outside the workflow don't have to read the workflow file.
- Each test step has its own time limit, so a hanging test stops in minutes. The build gets longer, because it can start without a saved build folder.
