# Competitive research: how similar tools work and stay sticky

Written Dec 10, 2026. Storage figures are each vendor's own claims unless the table says otherwise.

## Summary

The tools that last capture text instead of pixels. They turn what they capture into a short daily recap that people actually read, and they give AI a small filtered slice of the data, not the whole archive. The tools that failed drained batteries, filled disks, asked people to search a pile they never searched, or depended on a company that pivoted. Rewind's Mac app stopped capturing on Dec 19, 2025, after Meta bought Limitless, and Mem shuts down on Jan 15, 2027.

## Comparison

| Tool | Status | Capture | Storage | Where data lives | AI and API | Habit hook |
| --- | --- | --- | --- | --- | --- | --- |
| Rewind (Mac) | Dead, capture off since Dec 2025 | Continuous screen video, OCR, Zoom audio | About 11 to 24 GB a month, as users reported | Local, not fully encrypted | Cloud LLM, limited API | Global hotkey, scrub back in time |
| Microsoft Recall | Shipping, opt-in | Periodic screenshots, on-device OCR and vectors | Cap of 25, 75 or 150 GB set by drive size, plus an age limit of 30 to 180 days | Local, TPM-encrypted, Windows Hello | On-device only, no MCP | Timeline, Click to Do |
| Screenpipe | Active, open source | Event-driven, Accessibility tree first, OCR fallback, audio | About 5 to 10 GB a month | Local, with analytics on by default | REST, MCP, scheduled "pipes" | Scheduled pipes |
| Dayflow | Active, MIT | Screen chunks summarized by an LLM | A limit the user sets, with automatic purging | Local | Local or cloud models | Timeline cards, Daily Standup |
| Pieces LTM | Active | Clipboard, OCR, app and URL activity | 1 to 5 GB | Local, optional sync | MCP server | Day Recap, Morning Brief |
| Littlebird | Active | Screen text only, plus meeting audio | Text only, so small | Cloud, encrypted | Q&A, Gmail and Calendar | Daily briefing routines |
| Granola | Active | Device mic and system audio | Raw audio deleted after transcription | Cloud | Enhanced notes | Your own notes at the center |
| Mem | Shutting down Jan 2027 | Notes you write | Notes only | Cloud | Chat | Self-organizing notes |

## What makes these tools sticky

- **A recap that shows up on its own.** Every tool still growing in 2026 sends a summary on a schedule. Rewind relied on search alone, and it is gone.
- **One hotkey and an instant answer.** Rewind's search window, which opened in under a second from anywhere, was the feature people loved most.
- **Proof behind every claim.** Granola links each summary bullet to the transcript, so people can check the source in one click.
- **Value on day one.** Anything that needs weeks of history before it helps loses people during onboarding.
- **It plugs into tools people already use.** Pieces and Screenpipe expose MCP, so assistants can read them.
- **Visible privacy.** A pause button, an exclusion list and a clear status icon. Microsoft Recall's 2024 backlash is the lesson.

## Keeping storage and Claude's context small

Storage:
- Store text over pixels, and write only when something changed.
- Delete raw media once it has been processed.
- Keep a hard size cap plus an age cap, and delete the oldest data first.
- After a while, roll old detail up into daily summaries.

Context sent to Claude:
- Summaries come first.
- Search returns snippets, not pages.
- Every tool response has hard caps and a cursor for more.
- Claude filters by time, app or host before it reads any text.
- Later, each client could get its own scope, as Screenpipe's pipes do.

## Ranked recommendations

1. A storage budget with a size cap and an age cap, shown in the menu and in `recall status`.
2. Measure CPU, memory, battery and disk per hour on the M2 Air (#11) and publish the numbers.
3. MCP tools with hard caps that return snippets first. Mostly done on `m2-integration`.
4. A daily digest that becomes Claude's default context (#7).
5. Pause and resume in the menu, with a clear icon state. On `m2-integration`.
6. A global hotkey that opens search instantly.
7. Delete raw audio once it is transcribed.
8. Roll-up retention: after N days, keep only the digests.
9. Per-client MCP scopes.
10. A morning notification that links to yesterday's digest.
11. Keep the visual record (#22) small, and make it something people choose to turn on.
12. Keep "no telemetry, no account, open source" as a headline promise.

## Sources

- [9to5Mac: Rewind shutting down after Meta acquires Limitless](https://9to5mac.com/2025/12/05/rewind-limitless-meta-acquisition/)
- [Microsoft: Manage your Recall snapshots and disk space](https://support.microsoft.com/en-us/topic/2c35b596-5a96-4090-b791-c27fae75f660)
- [Screenpipe README](https://cdn.jsdelivr.net/gh/screenpipe/screenpipe@main/README.md)
- [Dayflow README](https://raw.githubusercontent.com/jerryzliu/dayflow/main/README.md)
- [Pieces Long-Term Memory docs](https://docs.pieces.app/products/desktop/long-term-memory)
- [TechCrunch: Littlebird raises $11M](https://techcrunch.com/2026/03/23/littlebird-raises-11m-to-capture-context-from-your-computer-so-you-can-query-your-data/)
- [Granola: what runs on device and in the cloud](https://www.granola.ai/blog/local-first-ai-notetaker-vs-cloud)
- [Unite.AI: Mem announces shutdown](https://unite.ai/mem-announces-ai-note-taking-shutdown-and-pauses-customer-billing)
