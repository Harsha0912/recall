# Contributing

Two people work on Recall: Harsha and his sister ([@kanjali17](https://github.com/kanjali17)), who is learning to code on this project. The rules below keep the work small and keep both of us reading each other's code.

## How we split the work

- Every change gets its own branch and its own pull request. Never commit straight to `main`.
- Keep pull requests small. One idea per PR. If the description needs the word "also", it is probably two PRs.
- The other person reviews. Harsha reviews kanjali17's PRs and kanjali17 reviews Harsha's. Reviewing is how you learn the parts of the code you did not write, so ask questions in the review, even ones that feel basic.
- Either of us (Harsha or kanjali17) can merge a pull request once CI passes and the other person, or a review you asked for, has looked at it. kanjali17 does not need Harsha's approval to merge her own reviewed work.
- When a PR depends on another open PR, branch from that PR's branch and set it as the base. CI runs on these stacked PRs too.

## Run it locally

You need an Apple Silicon Mac with Xcode 26 or newer. The package needs Swift 6.2 (`swift-tools-version: 6.2`), which first shipped with Xcode 26, and Xcode 26 needs macOS 15.6 or newer. The app you build still runs on macOS 14. Nothing else to install. `swift format` ships with Xcode.

```sh
swift build                                                        # compile everything
swift format lint --strict --recursive Sources Tests Package.swift # check style
scripts/check-no-comments.sh                                       # check for code comments
swift test                                                         # run the tests
RECALL_SIGN_IDENTITY=- scripts/build-app.sh                        # build Recall.app, signed ad hoc
```

If lint complains, this fixes most problems for you:

```sh
swift format format --in-place --recursive Sources Tests Package.swift
```

Run all five before you push. CI (`.github/workflows/ci.yml`) runs the same steps on every pull request, plus the comment check's self-test, in this order: Build, Lint, No comments, No comments self-test, Test, and Build Recall.app. A PR cannot merge until they pass. The last step checks that the app bundle assembles and passes code signature checks. CI has no certificate, so it signs ad hoc with `RECALL_SIGN_IDENTITY=-`.

`swift test` never touches the Keychain or your real data. Tests use in-memory keys and temporary folders.

To look at the command line tool:

```sh
swift run recall --help
```

To try the menu bar app, give it a throwaway data folder and throwaway Keychain items, so it never touches your real history in `~/Recall` or your real keys:

```sh
RECALL_DATA_DIR=$(mktemp -d) RECALL_KEYCHAIN_SERVICE=io.github.harsha0912.recall.dev swift run RecallApp
```

It still records for real, with the visual record on, and it still needs Accessibility, Screen Recording and Microphone. Your installed Recall.app's switches do not carry over: this build is not signed like Recall.app, and because it starts from a terminal, macOS may ask for the permissions on behalf of your terminal app. Quit it from its menu when you are done. Afterwards, delete the throwaway Keychain items in Keychain Access: search for `io.github.harsha0912.recall.dev`.

Do not run `swift run RecallApp`, or a `swift run recall` command that reads history, without those two variables. It would read and write your real `~/Recall`, and the Keychain would ask for your password because the build is not signed like Recall.app.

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
- No code comments. See the next section.
- No clever tricks. If you had to think hard to write it, rewrite it so the next person does not have to think hard to read it.
- Write docs in plain words. Sentence-case headings, active voice, no em dashes.

## No code comments

The code has no comments at all. Good names and tests should tell you what the code does. When you want to explain why, write it down where everyone looks first:

- How a part works goes in ARCHITECTURE.md.
- Why we chose something goes in DECISIONS.md, as a dated entry.

A few lines stay because a tool needs them: the `#!` line at the top of a script, `// swift-tools-version` in Package.swift, `// swift-format-ignore` lines, and `# shellcheck` lines. Text inside strings is fine too, like a URL with `//` or a colour like `#fff`.

To check your branch, run:

```sh
scripts/check-no-comments.sh
```

It prints the file and line of every comment it finds. It reads `Sources`, `Tests`, `scripts`, `bench`, `.github`, `Package.swift` and `.gitignore`. CI runs it, and runs `scripts/check-no-comments.sh --self-test` too, which checks the cases it is meant to catch and the ones it must leave alone.

## Decisions

When you make a choice someone might later ask "why?" about, add a dated entry to DECISIONS.md in the same PR.
