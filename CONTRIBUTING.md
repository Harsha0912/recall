# Contributing

Two people work on Recall: Harsha and his sister ([@kanjali17](https://github.com/kanjali17)), who is learning to code on this project. The rules below keep the work small and keep both of us reading each other's code.

## How we split the work

- Every change gets its own branch and its own pull request. Never commit straight to `main`.
- Keep pull requests small. One idea per PR. If the description needs the word "also", it is probably two PRs.
- The other person reviews. Harsha reviews kanjali17's PRs and kanjali17 reviews Harsha's. Reviewing is how you learn the parts of the code you did not write, so ask questions in the review, even ones that feel basic.
- The author merges after approval and green CI.
- When a PR depends on another open PR, branch from that PR's branch and set it as the base. CI runs on these stacked PRs too.

## Run it locally

You need macOS 14 or newer on Apple Silicon and Xcode 16 or newer. Nothing else to install. `swift format` ships with Xcode.

```sh
swift build                                                        # compile everything
swift format lint --strict --recursive Sources Tests Package.swift # check style
swift test                                                         # run the tests
/usr/bin/python3 scripts/test_measure_resources.py                 # test the resource measurement math
scripts/build-app.sh                                               # build and sign Recall.app
```

If lint complains, this fixes most problems for you:

```sh
swift format format --in-place --recursive Sources Tests Package.swift
```

Run all five before you push. CI runs the same five commands (it signs the app ad hoc) and a PR cannot merge until they pass.

To try the command line tool or the menu bar app:

```sh
swift run recall --help
swift run RecallApp
```

## Pick a good first issue

1. Open the [issues labeled `good first issue`](https://github.com/Harsha0912/recall/labels/good%20first%20issue).
2. Pick one nobody is assigned to, and assign yourself so we do not both do it.
3. If anything in the issue is unclear, ask in a comment before you write code.
4. Make a branch named after the issue, for example `fix-12-exclusion-case`.

Good first issues touch one module, come with a test to write, and have a clear "done".

## Write a good PR description

The template asks for three things:

- **What** changed, in a sentence or two.
- **Why** it changed. Link the issue if there is one.
- **How to test** it: the exact commands, and what you should see.

Add a screenshot for anything you can see in the menu bar. Keep the description short. The reviewer reads the code too.

## Style

- Small files with one main type each.
- Names that say what a thing is. `captureInterval`, not `ci`.
- A short doc comment on each type that says why it exists. Skip comments that only repeat the code.
- No clever tricks. If you had to think hard to write it, rewrite it so the next person does not have to think hard to read it.
- Write docs in plain words. Sentence-case headings, active voice, no em dashes.

## Decisions

When you make a choice someone might later ask "why?" about, add a dated entry to DECISIONS.md in the same PR.
