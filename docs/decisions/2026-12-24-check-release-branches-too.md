# Check release branches like main

A release gets its own branch, `release/<version>`, so `main` can stay open while that version is tested. Until now GitHub checked only pull requests and pushes to `main`, and ran the package check only for `main`.

- A push to `release/**` now runs all of them. It never skips tests because a pull request already passed; `ci_tested.py` allows that only on `main`.
- Each branch has its own line, so a run on a release branch never replaces a waiting run on `main`, or the other way round. They still share the Macs GitHub gives us, so either can wait for a free one.
- The pushed commit must contain this change, because GitHub reads the workflow from it. A release branch started from an older commit gets no checks.
- Only `main` saves its build folder, so release runs can't push that copy out of GitHub's storage. They start from it.

Cost: each push to a release branch takes three Macs.
