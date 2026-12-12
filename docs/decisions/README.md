# Decisions

One file per decision, for choices someone might later ask "why?" about.

## Add one

Create a file in this folder in the same pull request as the change:

```text
docs/decisions/2026-12-13-short-name-of-the-choice.md
```

- Start the name with the date you write it, then a few words in lowercase joined by hyphens.
- Start the file with a heading that says the decision as a sentence, for example `# Record private windows only when the config says so`.
- Say what you chose, why, and what it costs. Name the files and tests a reader should open.
- Use plain words, sentence-case headings, active voice and no em dashes, as in CONTRIBUTING.md.

When a decision changes, add a new file that names the old one. Do not edit the old file except to fix a mistake in it.

## Why a folder

Every pull request used to add its entry at the end of `DECISIONS.md`. Two open pull requests then always conflicted in that file, and each fix pushed a new commit that restarted CI. Files with different names never conflict.

## Older decisions

Everything decided up to 2026-12-12 is in [`DECISIONS.md`](../../DECISIONS.md) at the top of the repository. That file is now an archive: read it, but do not add to it.
