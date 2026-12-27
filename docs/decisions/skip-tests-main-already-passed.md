# Main skips tests that already passed on the same files

December 21, 2026

In 18 of the last 24 merges, `main` tested exactly the files its pull request had just tested.

`scripts/ci_tested.py` lets `main` skip the quick checks, the test build and the tests when all of this is true:

- the commit on `main` is the merge of a pull request in this repository
- that pull request's own head has a completed, passing run of `ci.yml` in this repository, with every part passed
- no run of that check on the same head started later without passing
- that run recorded the same file tree as the commit on `main`, where the tree is the pull request merged into its base

A pull request in a stack may have another branch as its base. Since December 24 it counts too, because the files must be the same either way. When a whole stack merges at once and `main` hasn't moved since, the check of its top pull request already tested all of it.

Anything missing, different or unreadable means everything runs. So does "Re-run all jobs", which is how to force a full run. Recall.app is always built and tested on `main`. The result links to the run it relied on.

A pull request from a fork can change its workflow and record whatever it likes. That only counts for its own head, so it can't vouch for another change. The same tree also means the same workflow and scripts, which were reviewed before merging.

The second run sometimes caught a test that fails only now and then. Now fewer of those show up here.
