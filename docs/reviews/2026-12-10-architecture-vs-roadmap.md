# Architecture vs roadmap (Dec 10, 2026)

This is a snapshot from Dec 10, 2026, so check the code before you trust any line in it. docs/ROADMAP.md has the current goals.

## Where things stand

`main` holds Milestone 1. That is a menu bar app that reads screen text through Accessibility, skips private apps and sites, masks secrets, and stores everything in an encrypted database, plus `recall search`. Everything else is on `m2-integration` (PR 32), which is not merged yet: audio, transcripts, the visual record, meaning search, the search page, the REST API and the MCP server. PRs 91 (sleep and wake) and 92 (storage) are stacked on it.

| Milestone | On main | Written, including unmerged PRs |
| --- | --- | --- |
| 1: foundation and screen tracer | About 80% | About 95% |
| 2: audio, vector search, menu bar, server | About 5% | About 85% |
| 3: search page, digest, measurement, storage | 0% | About 60% |
| Later: nightly digest (#7) | About 10% | About 20% |

These percentages are estimates. They come from each issue's task list, checked against the code.

## What blocks the end product

1. Review and merge PR 32, then PRs 91 and 92.
2. `main` and the branch are drifting apart. Fixes that land on `main` have to be merged into the branch as well.
3. The hardware runs (#17, #18) need a person at the M2 Air.
4. Nobody has walked through first-run setup on a clean Mac yet (#10).

## Claude context review of PR 32

1. `get_timeline` returned the oldest entries first. Done in PR 106: it now returns the newest first and has a cursor.
2. MCP output was too big. Done in PR 103: compact JSON, about 30 entries by default, and shorter text.
3. There was no "what am I doing" tool. Done in PR 120: `get_recent_activity`.
4. The person's searches were not listed. Done in PR 107: `get_web_searches`.
5. The tool descriptions now say when to call each tool and give the user's time zone. Done in PR 119.
6. Every tool is marked `readOnlyHint`. Done in PR 121.
7. `recall mcp` failed on a fresh install. Done in PR 134: it now starts and explains that nothing has been recorded yet.
8. Still open: `get_digest` has nothing to return until the digest exists (#7).

## First-run UX review

1. Installing means building from source. A signed .dmg or a Homebrew cask is what people without a developer background need.
2. Connecting Claude takes a terminal command. Add a "Connect to Claude" step to onboarding and the menu.
3. The menu has an item that opens the search page (PR 136). The page needs the local server, which is off by default, and the server has no menu switch.
4. The privacy text in onboarding points people at terminal commands instead of the menu.
5. Onboarding says the mic records "in calls", but it records whenever Recall is not paused.

## Code quality on main

Main is small, readable and well tested. The weak spots are code that nothing calls, two privacy rules that are each split across two files, and duplicated checks of the capture interval. These cleanups should wait until PR 32 merges, because the branch touches the same files.
