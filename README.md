# Recall shared work

This branch holds the Beads task list for Recall. Each successful update is immediately visible to the other team on its next read. Use this list for assignments, priority, blockers and handoffs. Use application PRs for code and review. Never merge this branch into main.

## Start a session

Use Python 3, Git and the Beads CLI (`bd`, tested with 1.4.0). From a Recall checkout with this repository as origin, fetch the board helper and review it before use.

```sh
git fetch --no-tags origin refs/heads/beads-live:refs/remotes/origin/beads-live
board=$(mktemp)
git show origin/beads-live:board.py > "$board"
cat "$board"
export BEADS_ACTOR="$(gh api user --jq .login)"
python3 "$board" list
python3 "$board" ready
python3 "$board" show recall-9ag
```

Set BEADS_ACTOR to your public GitHub username if you do not use the GitHub CLI. All task fields and history on this branch are public. Keep personal data, credentials, device details, paths and recordings out. The helper imports into a temporary database and never uses the checkout's Beads database or stages code.

## Coordinate

Choose a specific ready task. Check its owner and open PRs. Claim it before starting. A lead agent should coordinate workers that share the same account. Copy the task ID into the PR. Use the actual ID in place of the examples.

| Action | Command |
| --- | --- |
| Add a task | `python3 "$board" new "Title" --parent EPIC_ID --priority 2` |
| Claim | `python3 "$board" claim ID` |
| Record a decision or handoff | `python3 "$board" note ID "What changed, evidence, PR link and next step"` |
| Block | `python3 "$board" block ID "What is needed and who can unblock it"` |
| Add a dependency | `python3 "$board" depend ID BLOCKER_ID` |
| Check blockers | `python3 "$board" blocked` |
| Resume | `python3 "$board" resume ID "What cleared the blocker"` |
| Return to the ready queue | `python3 "$board" release ID "What remains and where to start"` |
| Close after verification | `python3 "$board" done ID "Verified in PR or test result"` |

Each call fetches the latest board. Writes publish the affected task directly to this branch. Concurrent pushes fail safely. Re-read the task and its owner before retrying. Never force-push or replace the file with a stale export. If your session cannot write this branch, coordinate through [issue #148](https://github.com/Harsha0912/recall/issues/148) and wait for confirmation before overlapping work.

The original list on main is the initial snapshot. Keep tracker updates here so claims never wait on an application PR. An independent Beads UI or local database needs a refresh from this branch. Editing a local copy alone does not publish it.
