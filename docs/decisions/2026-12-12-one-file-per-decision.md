# Each decision gets its own file

Decisions now go in `docs/decisions/`, one file each, named by date and a few words. `DECISIONS.md` stays as the archive of every decision written before this change and gets no new entries.

## Why

Every pull request added its entry to `DECISIONS.md`, most of them at the end. On 2026-12-12 about twenty pull requests were open, and whenever one merged, the others that touched the same part of the file showed a conflict. Resolving it meant a new commit, which cancelled the CI run in progress and sent the pull request to the back of the queue. Moving entries to the middle of the file only helped until two pull requests picked the same place.

Separate files cannot conflict unless two pull requests pick the same name, and the date plus a few words makes that unlikely.

## What it costs

The history is now in two places: `DECISIONS.md` for older decisions, and this folder, sorted by name, for newer ones. The folder's README says so, and so does the top of `DECISIONS.md`.

We did not split the old file into separate files. That would rewrite 190 entries for no gain, and every link to a heading in it keeps working. Its entries are not in strict date order, because some were inserted in the middle to avoid conflicts, so search it by heading or date instead of reading it top to bottom.

## What changed with it

- `DECISIONS.md` has a new first paragraph saying it is the archive.
- `CONTRIBUTING.md`, the pull request template, `docs/ROADMAP.md`, `README.md` and `ARCHITECTURE.md` point here.
- `scripts/check-no-comments.sh` names this folder in its message.
