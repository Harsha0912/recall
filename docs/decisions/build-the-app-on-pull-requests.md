# Pull requests build and test Recall.app too

December 22, 2026

Only `main` used to build Recall.app and run its MCP test. When `main` skipped tests that had already passed on the same files, that job still took about 11 minutes.

Now the `package` job runs on the pull request, beside the two test jobs, which take longer. Its result is recorded with theirs, so `main` skips all three jobs when the same files already passed, and runs all three when anything differs. The app that passed was built from exactly the files on `main`.

A pull request now uses three of the five Macs GitHub runs at once, so two of them checking together wait for each other. That is why changes are merged in batches, one pull request at a time. `main` needs only one Mac for a while when it skips.

The app built on a pull request carries the date and revision of GitHub's temporary merge. Nobody installs it.

GitHub lets only `main` save a build folder that every pull request can use. A separate workflow does that after each push to `main`, and no result waits for it. If it fails, later checks use an older folder and take longer. They still build the files they test.

That workflow saves the folder only after Recall.app was built in the same run. The folder also records which files it was built from. Saving that record without a finished app build could make a later check reuse old app code.
