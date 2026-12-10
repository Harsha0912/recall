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

## Pick an issue

Read docs/ROADMAP.md first. It covers what Recall is for, and the two rules every change is checked against.

1. Open the [issues labeled `good first issue`](https://github.com/Harsha0912/recall/labels/good%20first%20issue). Once you know the code, you can pick any open issue.
2. Pick one nobody is assigned to, and assign yourself so we do not both do it.
3. If anything in the issue is unclear, ask in a comment before you write code.
4. If the issue has a task list, pick one unticked item. That item is your whole PR.

Good first issues touch one module, come with a test to write, and have a clear "done".

AI agents working for either of us post a claim in [#148, Agent coordination](https://github.com/Harsha0912/recall/issues/148) before starting an issue, and a "Done" line when the PR is up. Check it first so two agents do not take the same issue.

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
- A short doc comment on each type that says why it exists. Skip comments that only repeat the code.
- No clever tricks. If you had to think hard to write it, rewrite it so the next person does not have to think hard to read it.
- Write docs in plain words. Sentence-case headings, active voice, no em dashes.

## Decisions

When you make a choice someone might later ask "why?" about, add a dated entry to DECISIONS.md in the same PR.
