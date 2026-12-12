# Roadmap and goals

Read this before you pick up work on Recall, whether you are a person or an agent. It is short on purpose. ARCHITECTURE.md explains how the code works. `docs/decisions/` explains why, one file per decision, and DECISIONS.md holds the decisions made up to 2026-12-12.

## The goal

Recall gives an AI assistant such as Claude the context it lacks about the person it is helping: what they worked on, which apps, windows and pages they had open, what they searched for, and what was said in their calls. All of it is recorded locally on their Mac and served through the `recall mcp` server. People also use it directly, through `recall search` and the search page.

## Two rules every change is checked against

1. **Don't flood Claude.** Every MCP tool answers with a small, capped result that puts the most recent items first, with a way to page back for more. Give summaries and lists before raw text. `get_recent_activity` lists windows and leaves out their text. `get_web_searches` lists each search only once. Search returns short snippets, not whole pages. A vague question should cost a few hundred bytes, not a week of history.
2. **Don't flood the disk.** Store text, not pixels, wherever that is possible. Write only when something changed, and write nothing during silence. Store repeated text once. Keep a hard size budget and delete the oldest data first (#34, #35, #36, PR 92). Delete raw audio once it has been transcribed. Keep the visual record small, and make it something people choose to turn on.

## Milestones

| Milestone | What it is | Where it is (Dec 10, 2026) |
| --- | --- | --- |
| 1: foundation and screen tracer | Accessibility text, exclusions, redaction, encrypted SQLite with FTS5, `recall search`, signed app | On `main`. OCR fallback and the M2 Air benchmark (#17) are still open. |
| 2: audio, meaning search, menu bar, server | Mic and system audio, transcripts, local embeddings, menu controls, REST and MCP server, onboarding | Written on `m2-integration` (PR 32), not merged into `main` yet. PRs 91 and 92 are stacked on top of it. |
| 3: search page, digest, measurement, storage | Search page, storage budget, resource numbers, daily digest | The search page and storage work (PR 92) are on the branch. The digest (#7) is not built yet. |

## What is next, roughly in order

1. Review PR 32 and merge it into `main`, then merge 91 and 92.
2. Build the daily digest (#7): a short Markdown recap of each day. It becomes what Claude reads first, before raw moments. Plain rules (top apps, pages and searches) come before any model.
3. Make first-run setup something a person without a developer background can get through. That means a "Connect to Claude" step in onboarding and the menu, the server switch in the menu, and a signed download instead of a build from source.
4. Run the hardware measurements (#11, #17, #18). These need a person at the M2 Air.

## Background

- [docs/research/competitors.md](research/competitors.md): how similar tools work, why some of them failed, and what Recall should borrow.
- [docs/reviews/2026-12-10-architecture-vs-roadmap.md](reviews/2026-12-10-architecture-vs-roadmap.md): a snapshot of progress and the review findings.
