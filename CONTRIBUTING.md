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
scripts/check-test-waits.sh                                        # check for tests that wait on a short clock
swift test                                                         # run the tests
/usr/bin/python3 scripts/test_measure_resources.py                 # test the resource measurement math
RECALL_SIGN_IDENTITY=- scripts/build-app.sh                        # build Recall.app, signed ad hoc
```

If lint complains, this fixes most problems for you:

```sh
swift format format --in-place --recursive Sources Tests Package.swift
```

Run all six before you push. [CI](.github/workflows/ci.yml) splits the work over two Macs. One runs the main and app tests. The other runs lint and the other quick checks first, then the tests that must run one at a time. Both restore the cached build folder and build before testing. The `build-lint-test` result is green only when every part passed.

[scripts/ci.sh](scripts/ci.sh) holds the test groups and the checks, so you can run a part the way CI does: `scripts/ci.sh quick`, or `scripts/ci.sh build serial`. Add a test that can't share the Mac with others to the lists at the top of that file.

Only pushes to main save the debug build folder and run `scripts/build-app.sh`. That script compiles the release binaries, assembles Recall.app and checks its signature. CI signs ad hoc with `RECALL_SIGN_IDENTITY=-`. Run the script locally when you change `scripts/`, `Package.swift` or bundled resources.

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

## Pick an issue

Read docs/ROADMAP.md first. It covers what Recall is for, and the two rules every change is checked against.

1. Open the [issues labeled `good first issue`](https://github.com/Harsha0912/recall/labels/good%20first%20issue). Once you know the code, you can pick any open issue.
2. Pick one nobody is assigned to, and assign yourself so we do not both do it.
3. If anything in the issue is unclear, ask in a comment before you write code.
4. If the issue has a task list, pick one unticked item. That item is your whole PR.

Good first issues touch one module, come with a test to write, and have a clear "done".

## Coordinate work in Plane

The team uses the Recall project in Plane (`RECAL`) for assignments, blockers, and handoffs. Connect your agent to [Plane's MCP server](https://developers.plane.so/dev-tools/mcp-server) with your own account. Use the web app for actions the server does not support.

1. Check the work item, recent comments, and open PRs for overlap. Agree on scope with the current owner before editing the same files.
2. Find or create one item for the task. Assign it to the owner and set it to **In Progress**. Comment with the branch and scope before editing. Check the assignment and comments again for competing claims.
3. Link the GitHub issue and PR. Record decisions and blockers as they happen. Say who can unblock the work.
4. At handoff, record what is local, what merged, what is running, and the next step. Mark the item **Done** only after recording verification results and any skipped checks.

Outside contributors can work through GitHub issues and PRs. If you need team access, ask a maintainer in [#148](https://github.com/Harsha0912/recall/issues/148). Keep email addresses and credentials out of public issues.

## Make a branch

Start from an up-to-date `main`:

```sh
git switch main
git pull
git switch -c fix-12-exclusion-case
```

Name the branch so the other person can guess what is in it without opening it:

- For an issue, use a short verb, the issue number and a few words: `fix-14-sendgrid-npm-redaction`, `docs-12-contributing-guide`, `add-40-pause-shortcut`.
- For a bigger piece of work with no single issue, a short topic is fine: `install`, `search-ui`, `audio-capture`.
- Lowercase words joined by hyphens. No spaces and no people's names.
- Branches made by tools, such as `claude/...`, keep the name the tool gives them.

If your work needs code from another open PR, branch from that PR's branch instead of `main` (see "How we split the work" above).

## Commit

Commit in small steps that each leave the build working. A reviewer reads the commits one by one, so each one should make sense on its own.

Write the first line of the message like this:

- Say what the commit does, as an instruction: "Add", "Fix", "Show", "Match", "Document".
- Start with a capital letter and leave off the full stop.
- Keep it short, ideally under 70 characters.
- Use plain words a user could follow. No `feat:` or `fix:` prefixes, no emoji.

Real examples from this repo:

```text
Test that Vivaldi and Opera count as browsers
Search punctuated words as phrases so github.com finds github.com
Wait up to 5 s for a locked database and keep the capture loop running
```

Before you push, run the commands in "Run it locally".

Add your changed files and commit:

```sh
git add CONTRIBUTING.md
git commit -m "Fix typo in the install steps"
```

If the reason for the change is not obvious, leave out `-m`. Git then opens an editor. Write the first line, leave a blank line, and add a short body that says why. Save and close the editor to finish the commit.

## Open a pull request

1. Push your branch. `HEAD` means the branch you are on, so you do not have to type its name:

   ```sh
   git push -u origin HEAD
   ```

2. GitHub prints a link. Open it, or go to the repo page and click **Compare & pull request**.
3. Check the base branch. It is `main`, unless you branched from another PR's branch.
4. Give the PR a title in the same style as a commit's first line, for example "Test that Vivaldi and Opera count as browsers".
5. Fill in the template (see the next section) and tick the checklist items that are true. In **Why**, write `Closes #12` only if the PR finishes the whole issue. If it does one item of an issue's task list, write `Part of #12` instead, and tick that item in the issue after the merge.
6. Ask the other person to review: click **Reviewers** on the right and pick them.
7. Wait for CI. If a check goes red, click **Details**, fix the problem on the same branch and push again. The PR updates by itself.
8. Answer every review comment, either with a change or a reply. Push fixes as new commits so the reviewer can see what changed.
9. After approval and green CI, click **Merge pull request** and then **Delete branch**.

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
- Why we chose something goes in a new file in `docs/decisions/`.

A few lines stay because a tool needs them: the `#!` line at the top of a script, `// swift-tools-version` in Package.swift, `// swift-format-ignore` lines, and `# shellcheck` lines. Text inside strings is fine too, like a URL with `//` or a colour like `#fff`.

To check your branch, run:

```sh
scripts/check-no-comments.sh
```

It prints the file and line of every comment it finds. It reads `Sources`, `Tests`, `scripts`, `bench`, `.github`, `Package.swift` and `.gitignore`. CI runs it, and runs `scripts/check-no-comments.sh --self-test` too, which checks the cases it is meant to catch and the ones it must leave alone.

## Waiting in tests

A test that gives up after a few seconds fails on a busy Mac even when Recall is right. Use the shared waits in `Tests/RecallProcessTestSupport/Waiting.swift`:

- `try await waitUntil("the microphone to stop") { !mic.isRunning }` waits for something to happen. It returns as soon as it does, and fails with the place and the text after three minutes.
- `try waitOnThisThread("the file") { ... }` is the same for a test that cannot use `await`.
- `#expect(try await staysFalse { mic.isRunning })` is for something that must not happen. It watches for a moment and then moves on.

`scripts/check-test-waits.sh` looks for new sleeps right before a check, new limits under 60 seconds and new private loops that wait. It knows the usual ways to write them, not every one. The ones we already had are listed in `scripts/test-waits-known.txt`. When you remove or change one, update the list:

```sh
scripts/check-test-waits.sh --list > scripts/test-waits-known.txt
```

Add a new one to the list only when the short time is what the test is about, such as a lock that must give up, or when the check is wrong about it. Say so in the pull request.

To prove that a test fails without its fix, you can shorten the three minutes with `RECALL_LONGEST_WAIT=60`. It takes whole seconds from 60 to 180 and ignores anything else. Always run both, with the same number:

1. With the fix, the test must pass.
2. Without the fix, it must fail.

If you skip the first run, a busy Mac can make the test fail by itself, and that proves nothing. If the first run fails, use a higher number. Never set it for CI or a full run.

## Decisions

When you make a choice someone might later ask "why?" about, add a file to `docs/decisions/` in the same PR. Name it by date and a few words, like `2026-12-12-one-file-per-decision.md`. [`docs/decisions/README.md`](docs/decisions/README.md) says what goes in it.

Do not add to `DECISIONS.md`. It is the archive of the decisions written before the folder existed. It used to take a new entry from every pull request, so open pull requests kept conflicting there. Separate files do not.
