# Test Recall on a separate Mac

The [synthetic workday](synthetic-workday.md) is the first check. It runs on a local checkout without an installed copy of Recall or a logged-in desktop. Real screen capture, audio, permissions and updates have separate acceptance checks. Keep a daily-use machine on its existing benchmark.

## Prepare the test Mac

1. Use a dedicated standard macOS account on native hardware. Start with a clean login. Leave personal browsers, accounts, cloud drives and messages signed out. Use generated content only.
2. Record the Mac model, memory, macOS build, display layout, power source and free disk space. A 16 GB machine exercises the heavy tier. It cannot establish how an 8 GB machine behaves.
3. Prepare Xcode, Python 3 and the pinned dependencies in a separate checkout. Record the source revision and any edits. Reserve space for the toolchain, build products and optional models separately from the test data.
4. Start from a fresh private directory for each run. For the first desktop trial, limit fixture data to 2 GB, require at least 10 GB free, and stop on a limit or after 30 minutes. These are operator limits for that trial. The headless runner creates and removes its own temporary database. Keep only aggregate reports after review. Never reuse a personal directory or delete an unfamiliar folder.
5. Start with `scripts/verify-workday.py`. Require a zero exit, a matching revision and fixture ID, 4 of 4 correct on both search paths and zero missing allowed events. Investigate any appearance of an excluded marker before trying real capture. Record skipped checks separately.

## What requires a person

| Check | Setup and proof |
| --- | --- |
| Offline fixture | Headless. Verify both allowed control events, the blocked event and the transcript in the same run. Record the JSON report. |
| Packaged command | Headless. Run `scripts/test_mcp_stdio.py` with the packaged CLI in a disposable environment. Check tool discovery and the protocol separately from the in-process fixture. |
| First launch | Logged-in desktop. A person verifies the signing identity and approves the requested permissions. Use one dedicated test bundle, isolated keys, a throwaway data directory, distinct shortcuts and a loopback-only port. Stop if any point to personal data. |
| Recording and retrieval | Logged-in desktop. Show allowed synthetic text before and after the blocked app. Use a known synthetic speech clip only when playback is approved. Check actual search, transcript timing and MCP queries. Count misses and false positives per source. Keep no raw screenshots, audio or search responses in the report. |
| Resource use | On stable power, measure screen-only and microphone plus screen separately. Use three minutes for comparisons and ten minutes for acceptance. Record CPU, memory, disk growth, active time and gaps. Mark sleep and intentional pauses separately. |
| Lifecycle and update | Supervised session. Check real lock, wake, login, display changes and call deferrals. Record old and new build identities, the last healthy sample and first healthy replacement sample. Keep each build's metrics separate. Test rollback only with generated data. |

Stop on an unexpected permission prompt, wrong identity, missing positive control, exclusion leak, unplanned capture or insufficient space. A stopped or skipped check cannot pass. Close only the test process and retain the counts and failure reason. Start with a new fixture after a failure.

## Check screen images in a connected client

Use the [screen image verifier](visual-verification.md) to test discovery, recorded frames, refusal and replay through a local Codex session. Start with generated video. The separate desktop check requires a person at the test Mac.

## Check simulated lock and wake

Run `python3 -B scripts/test_sleep_cycle.py` to check the directory, row counts and shutdown logic with fakes. This check never launches the app.

The separate `scripts/verify-sleep-cycle.sh` launches a real test bundle and simulates lifecycle events. Use only in a supervised desktop trial. Supply the test bundle, a fresh path of the form `/private/tmp/recall-cycle-<unique-id>` and a unique disposable Keychain service suffix. The script creates the private folder and refuses to reuse it. It disables all four global shortcuts and turns off the server with port 3949 reserved in the test settings. Show changing synthetic text during both 20-second control windows. Screen moments must appear before and after lock. Every locked count must be zero. A skipped frame or audio check gives no evidence for that source. If shutdown fails, confirm the test process has stopped before leaving the session.

## Proposed private job transport

This is a design for a later trial. The runner installs no service and opens no port.

- Use a dedicated test host on a private tailnet. Limit an eventual [Tailscale grant](https://tailscale.com/docs/reference/syntax/grants) to the approved operator device, the test host and one job endpoint. Review existing grants and test both allowed and denied clients before enabling it. Keep Recall's API and MCP local.
- Accept a fixed job such as `workday-v1`, an approved build digest, a one-use job ID and an expiry time. Reject replayed, unknown, expired or concurrent jobs. Never accept commands, shell arguments, paths, environment overrides, arbitrary revisions or uploaded input.
- Run under an unprivileged test account. Verify the reviewed runner and build locally. Enforce a timeout, a scratch quota and a minimum free-space reserve. Refuse desktop, microphone, lifecycle and installer jobs without local supervision.
- Return only the job ID, build identity, fixture ID, aggregate counts, timings and skip or error codes. Have the operator verify access revocation and a failed connection from an unapproved device before retaining any remote setup.
