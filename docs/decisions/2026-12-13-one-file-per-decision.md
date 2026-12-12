# Each decision gets its own file

From 2026-12-13, decisions go in `docs/decisions/`, one file each, named by date and a few words. `DECISIONS.md` stays as the archive of everything before that date and gets no new entries.

## Why

Every pull request added its entry at the end of `DECISIONS.md`. On 2026-12-12 about twenty pull requests were open, and whenever one merged, every other one that touched the file showed a conflict. Resolving it meant a new commit, which cancelled the CI run in progress and sent the pull request to the back of the queue. Moving entries to the middle of the file only helped until two pull requests picked the same place.

Separate files cannot conflict unless two pull requests pick the same name, and the date plus a few words makes that unlikely.

## What it costs

Reading the history in order now means two places: `DECISIONS.md` up to 2026-12-12, then this folder sorted by name. The folder's README says so, and so does the top of `DECISIONS.md`.

The old file was not split into separate files. That would rewrite 190 entries for no gain, and every link to a heading in it keeps working.

## What changed with it

- `CONTRIBUTING.md` and the pull request template point here.
- `scripts/check-no-comments.sh` names this folder in its message.
