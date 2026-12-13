# ReCall real-Mac verification checklist

Drafted on 2026-12-13 from `origin/main` at `b403605`. Our side drafted it; Harsha's side runs it on a Mac. It does the "Not proven" items in PR reviews #91, #92, #219, #224 and #281, and in today's PRs: merged 351, 354, 355, 356, 358, 359 and 360, and open 357, 361, 362 and 363.

**Ground rules (apply to every line)**

- Only use the throwaway copies under `/tmp/recall-mac/`, the data folders under `/tmp/recall-mac/`, and Keychain services named `io.github.harsha0912.recall.macchk*` or `.sleepcheck`. Never start, quit, configure or read `~/Applications/Recall.app`, `/Applications/Recall.app` or `~/Library/Application Support/Recall`. The production app can keep running. Leave it alone.
- In the raw Markdown, `\|` inside a table cell is a table escape. Type a plain `|` (the rendered view already shows `|`).
- Call the CLI only by its full path (`$R`), never as the `recall` on your PATH.
- Read data only through `$R` (`status`, `search --json | jq length`, `debug rows`). Write down **counts, app names and PASS/FAIL**. Never paste snippets, window titles, transcripts or frames into the results, the PR or chat. The only text the tests type is made up (filler lines and two fake keys).
- One sitting, about 57 minutes after the unattended prep. Fill in the Result column as you go. Any FAIL goes to the PR it came from, with the line ID.

---

## 0. Prep (before you start timing, about 20 min unattended)

| ID | Steps | Pass if |
|---|---|---|
| P1 | In the repo clone: `git fetch origin && T=/tmp/recall-mac && mkdir -p $T && git worktree add -b macchk $T/src-new origin/main && git worktree add --detach $T/src-old 8c2d584` (8c2d584 is the last commit before #320, which added schema step 7, and before #359, the one-time VACUUM) | Both worktrees exist |
| P2 | While #357 is still open, run `cd $T/src-new && git merge --no-edit origin/claude/pending-clips-count`. This is a local merge only, never pushed. Skip it once #357 is merged and P1 has picked it up. | Merge is clean |
| P3 | `(cd $T/src-new && scripts/build-app.sh) && cp -R $T/src-new/build/Recall.app $T/new.app && cp -R $T/new.app $T/sleep.app && (cd $T/src-old && scripts/build-app.sh) && cp -R $T/src-old/build/Recall.app $T/old.app` | Three `.app` copies are under `$T`, and `codesign --verify` passes inside build-app |
| P4 | Isolation baseline: `stat -f '%m' "$HOME/Library/Application Support/Recall/config.json" > $T/prod-mtime` (this reads metadata only, never the contents) | File written |
| P5 | Test audio: `yes "this is a recall call mode test sentence" \| head -40 > $T/say.txt && say -o $T/voice.aiff -f $T/say.txt && afconvert -f WAVE -d LEI16 $T/voice.aiff $T/voice.wav` | `$T/voice.wav` plays for about 2 min |
| P6 | Fake secrets (made up, safe to show): `python3 -c 'L=[f"filler line {i}" for i in range(80)];open("/tmp/recall-mac/c2a.txt","w").write("\n".join(L+["api_key:","Qm7vX2pL9tR4wZ8kN3bH6yJ1cF5dS0aE"]+L));open("/tmp/recall-mac/c2b.txt","w").write("\n".join(L+["sk-AbCdEfGhIjKlMnOpQrSt","UvWxYz0123456789abcd"]+L))'` | Two files |

**Env block.** Paste it into every Terminal tab you use, then run the guard.

```sh
T=/tmp/recall-mac
export RECALL_DATA_DIR=$T/data RECALL_KEYCHAIN_SERVICE=io.github.harsha0912.recall.macchk RECALL_TEST_HOOKS=1 RECALL_VIDEO_SEGMENT_SECONDS=10
A=$T/new.app/Contents/MacOS; R=$A/recall; O=$T/old.app/Contents/MacOS
L() { log show --last "${1:-5m}" --style compact --predicate 'subsystem == "io.github.harsha0912.recall" AND processImagePath CONTAINS "/recall-mac/"' | grep -E -o "$2"; }
now() { date -u +%FT%TZ; }
[[ $RECALL_DATA_DIR == /tmp/recall-mac/* && $RECALL_KEYCHAIN_SERVICE == *.macchk* ]] && echo GUARD-OK || echo STOP
```

| ID | Steps | Pass if | Result |
|---|---|---|---|
| S1 | `mkdir -p $T/data && echo '{"server":{"enabled":false,"port":3949},"recordPrivateWindows":false}' > $T/data/config.json && $A/RecallApp >/dev/null 2>&1 & sleep 10; $R status \| grep -E "Data folder\|Recall app\|Permissions"` | Data folder is `/tmp/recall-mac/data`, the app is `recording`, and Accessibility, Screen Recording and Microphone are all granted. If one is missing, grant it in System Settings (macOS may list Terminal as the app, not Recall) and relaunch. | |

---

## 1. CLI controls, menu bar and video saving (PR 219, 358) - 8 min

To set up PR 357's check (section 4), play instrumental music (no lyrics) through the speakers for the first 2 minutes of this section, so the microphone records sound with no words.

| ID | From | Steps | Pass if / Fail if | Leaves unverified | Result |
|---|---|---|---|---|---|
| B1 | #219 | `$R server on; sleep 2; $R status \| grep -o "listening on 127.0.0.1:3949"; curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:3949/v1/health; grep -c '"enabled" *: *true' $T/data/config.json` | PASS: listening, `200`, and `1`. FAIL: not listening after 5 s. | The menu toggle path, and token-protected endpoints | |
| B2 | #219 | `$R server off; sleep 2; $R status \| grep -c "listening on"; curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:3949/v1/health` | PASS: `0` and `000` (refused). FAIL: still listening. | The port being re-read only at launch (by design) | |
| B3 | #219 | Find the test copy's icon in the menu bar (it is a second Recall icon). In Light mode, then Dark mode: look at it while recording, then after `$R pause` and `$R resume`, then after `$R call-mode on` and `$R call-mode off` | PASS: a ring with an arrow, a dot while recording, two bars while paused, a phone added in call mode, and all legible in both modes. FAIL: blank, clipped or wrong state. | The padlock, `!`, X and starting states. The padlock can't be seen while locked. | |
| B4 | #219 | `open -R $T/new.app` in Finder. Then System Settings > Privacy & Security > Screen & System Audio Recording | PASS: the Finder shows the Recall icon, not a generic one. Record whether the copy is listed with its icon or Terminal is listed instead. | The permission-list icon when Terminal is the app macOS lists | |
| B5 | #219 | Command-drag the test icon to the far left of the status items. Make a menu-heavy app frontmost (Xcode, Word or similar) until the icon is behind the notch or in «. Wait 10 s and run `$R status \| grep -c "icon is not showing"`. Drag it back, wait 10 s, run it again. | PASS: `1` while hidden and `0` once it's back. FAIL: `0` while hidden. Macs where macOS doesn't report an overflowed item as hidden give this result too, so record the macOS version. | Displays without a notch, and full-screen apps | |
| B6 | #358 | After at least 60 s of recording, run `time $R status \| grep -i -o "[0-9]* segments saved"` three times, 20 s apart | PASS: the count goes up (segments are 10 s) and each call takes under 2 s. FAIL: the count stays at 0, or a call takes 5 s or more. | A stall while the database is busy (unit test only). The audio saver still retries inside its actor. | |
| B7 | #219, #358 | `before=$($R status \| grep -o "[0-9]* segments saved"); time $R quit; pgrep -f "$T/new.app/Contents/MacOS/RecallApp" \| wc -l; $R status \| grep -o "not running"` | PASS: quit returns in under 20 s with no error, `0` processes left, and `not running`. FAIL: a timeout, or the process is still there. | `quit` while an upgrade or Keychain prompt is in progress | |
| B8 | #358 | Relaunch: `$A/RecallApp >/dev/null 2>&1 & sleep 10; $R status \| grep -o "[0-9]* segments saved"` | PASS: the app is recording again. Record the counts from before and after the quit. | Whether a segment open at quit was saved. This only shows that nothing failed. | |

## 2. Privacy (PR 281, 351) - 7 min

| ID | From | Steps | Pass if / Fail if | Leaves unverified | Result |
|---|---|---|---|---|---|
| C1 | #281 | `osascript -e 'do shell script "true" with administrator privileges' &`. While the prompt is up, run `pgrep -lx SecurityAgent`. Leave the prompt up for 10 s, then click **Cancel** without typing anything. Then for each word in `osascript password changes`, run `$R search --mode keyword --app com.apple.SecurityAgent --since 5m --limit 100 --json <word> \| jq length` | PASS: SecurityAgent is running, and every count is `0`. FAIL: any count is 1 or more (record the count only). | Video: check C1v. Touch ID and other system prompts, whose bundle IDs are still unconfirmed. Keychain prompts raised by other apps. | |
| C1v | #281 | Note the time while the prompt is up. Then run `$R frame --at "<that time>" --out $T/c1.png && open $T/c1.png`. Look for yourself, record yes or no, and delete the PNG. | PASS: the password dialog does not appear in the frame. FAIL: it does. | The SecurityAgent helper processes | |
| C2a | #351 | `open -a TextEdit $T/c2a.txt`. Scroll until `api_key:` and the value line are both on screen and wait 6 s. Scroll one line at a time until `api_key:` has just gone off the top and the value is the first line, and wait 6 s. Scroll one more line and wait 6 s. Then run `$R search --mode keyword --since 5m --json Qm7vX2pL9tR4wZ8kN3bH6yJ1cF5dS0aE \| jq length` and `$R search --mode keyword --app TextEdit --since 5m --json REDACTED \| jq length` | PASS: `0`, then `1` or more. FAIL: the first count is 1 or more. | A window opened already scrolled past the label (a known gap). Apps other than TextEdit. | |
| C2b | #351 | Same as C2a with `$T/c2b.txt`: scroll until `sk-AbCd...` is just off the top and the tail line is first. Then run `$R search --mode keyword --since 5m --json UvWxYz0123456789abcd \| jq length` | PASS: `0`. FAIL: 1 or more. | Tails under 8 characters, which are not carried (by design) | |

## 3. Call mode with Chrome on another Space (PR 224) - 9 min

Wear headphones so the microphone doesn't pick up the test audio. Add a second Space in Mission Control. On Space 2, run `open -a "Google Chrome" $T/voice.wav` in a normal window, then go back to Space 1. Count only system-audio hits: `sys() { $R search --mode keyword --source audio --since "$1" --limit 200 --json sentence | jq '[.[]|select(.stream=="system")]|length'; }`.

| ID | From | Steps | Pass if / Fail if | Leaves unverified | Result |
|---|---|---|---|---|---|
| D1 | #224 | Setting off (the default): `$R call-mode on`, restart playback on Space 2, wait 60 s, then run `$R status \| grep -i -o "silenced[^;]*Google Chrome[^;]*" \| head -1` and, after 60 s more, `sys 3m` | PASS (old behaviour kept): the silenced line names Google Chrome and `sys` is `0`. FAIL: system audio was recorded with the setting off. | The exact length of the gap | |
| D2 | #224 | Set `"recordPrivateWindows": true` in `$T/data/config.json`, then `$R quit; $A/RecallApp >/dev/null 2>&1 & sleep 10; $R status \| grep "Private windows"; $R call-mode on`. Restart playback on Space 2, wait 60 s, run `$R status \| grep -c "silenced.*Google Chrome"`, wait 60 s, then run `sys 3m` | PASS: `recorded`, `0` silenced lines, and `sys` is 1 or more. FAIL: still silenced, or `sys` is `0` after the queue drains. | The cost: a blocked site playing in an unreadable window is recorded. Tor and Mullvad. Frame lateness. | |
| D3 | #224 | With the setting still on: on Space 2 open a Chrome Incognito window (Cmd-Shift-N), drag `$T/voice.wav` into it and play it. Wait 90 s, then run `sys 2m` | PASS: 1 or more (private windows are recorded, as configured). FAIL: `0`. | An Incognito window on screen with the setting off | |

## 4. Pending clips (PR 357, open) - 3 min

| ID | From | Steps | Pass if / Fail if | Leaves unverified | Result |
|---|---|---|---|---|---|
| G1 | #357 | `$R call-mode off; $R pause`. Every 30 s for up to 3 min, run `$R status \| grep -o "[a-z ,]*[0-9]* clips pending[^.]*"` until the queue reads idle | PASS: `0 clips pending`. A trailing `, N to try again at the next launch` is fine; record N. FAIL: a pending count above 0 once the queue is idle. If P2 was skipped and #357 isn't in the build, a FAIL just reproduces #66. | Whether the 5 clips in the issue were all no-words clips. An engine error during catch-up. A single 10-minute run as in the issue: this one is about 20 minutes of mixed recording. | |

Run `$R resume` before section 5.

## 5. Lock, sleep and wake (PR 91) - 15 min

Before you start, set System Settings > Lock Screen > "Require password after screen saver begins or display is turned off" to **5 minutes**. Write down the old value so you can put it back in the cleanup. Use `now` to note times, then add 2 s to the lock time and take 5 s off the unlock time.

| ID | From | Steps | Pass if / Fail if | Leaves unverified | Result |
|---|---|---|---|---|---|
| E1 | #91 | `scripts/verify-sleep-cycle.sh $T/sleep.app $T/sleep-data sleepcheck` (from `$T/src-new`) | PASS: the last line is `PASS  all steps`. FAIL: any `FAIL` line (copy just that step name). | Simulated transitions only, which is why E2 to E8 use real ones | |
| E2 | #91 | Apple menu > Sleep. Wait 60 s, wake the Mac and unlock it. Then run `$R status \| grep "Last transition"; L 5m "sleep \(system\)[^;]*\|every source stopped and saved before sleep\|wake \(system\)[^;]*"` | PASS: `wake (system)`, and the log shows the sleep line, then `every source stopped...`, then the wake line, in that order. FAIL: one is missing or out of order. | Closing the lid, as opposed to the menu | |
| E3 | #91 | `t0=$(now)`, then lock with Ctrl-Cmd-Q. Wait 60 s, unlock, and immediately run `t1=$(now)`. Run `$R debug rows --from <t0+2s> --to <t1-5s>` | PASS: `moments 0, frames 0, audio clips 0`. FAIL: any count above 0. | | |
| E4 | #91 | `$R call-mode on`, lock for 20 s, unlock. Then run `$R status \| grep -E "Note: call mode turned off because the screen locked\|Subsystems"` and record how many seconds after the unlock Subsystems reads recording | PASS: the note is there, call mode is off, and recording resumes within about 2 s. FAIL: call mode still on, or more than 10 s to resume (the probe lags the unlock notice). | The padlock icon, which can't be seen while locked | |
| E5 | #91 | `$R status \| grep "Lock check"; ls $T/data/lock-check.json` | PASS: `confirmed on this macOS build (<build>)` and the file exists. FAIL: `notices only` (record the build). | | |
| E6 | #91 | `t0=$(now); pmset displaysleepnow`. Speak for 30 s and wake the display (no unlock should be needed). Run `t1=$(now); $R debug rows --from <t0+2s> --to <t1-5s>` | PASS: frames `0` and audio clips 1 or more. FAIL: frames above 0, or audio clips `0`. | Display sleep from a hot corner | |
| E7 | #91 | With no lock (the 5-minute delay), run `pmset sleepnow`. Wait 30 s and wake with a key. Within 2 s, run `$R status \| grep -E "Subsystems\|Away"` | PASS: recording with no unlock, and no Away line. FAIL: away or starting for more than 5 s. | | |
| E8 | #91 | `$R call-mode on` and play `$T/voice.wav` in Chrome on Space 1 (headphones on). `t0=$(now)`, lock for 30 s while it plays, unlock, `t1=$(now)`. Run `$R debug rows --from <t0+2s> --to <t1-5s>` | PASS: `audio clips 0`. FAIL: 1 or more. | A stop that hangs during a lock (unit test only) | |
| E9 | #91 | `m0=$($R status \| grep -o "Moments saved: [0-9]*")`. Then 3 times: `pmset sleepnow`, wait 15 s, wake, switch windows for 10 s. Run `$R status \| grep -o "Moments saved: [0-9]*"` | PASS: the count has gone up after the last wake. FAIL: unchanged. | The 10-cycle soak from the PR | |
| E10 | #91 | Optional, only if there is a second account: switch to it with fast user switching, then back. Run `L 3m "another user is active"` | PASS: the line is there. FAIL: no line. Mark SKIP if there is no second account. | | |

Put back the "Require password" value you wrote down at the start. Then run `$R quit`.

## 6. Database upgrade, one-time VACUUM, storage budget and key lock (PR 92, 359, 356) - 10 min

This uses its own folder and service. Run `export RECALL_DATA_DIR=$T/up RECALL_KEYCHAIN_SERVICE=io.github.harsha0912.recall.macchk-up` and run the guard again.

| ID | From | Steps | Pass if / Fail if | Leaves unverified | Result |
|---|---|---|---|---|---|
| F1 | #92 | `mkdir -p $T/up && $O/RecallApp >/dev/null 2>&1 &`. Switch between 3 or 4 windows (TextEdit with c2a.txt, Finder, Terminal) for 2 min. Run `$O/recall status \| grep "Moments saved"` and note it as N | PASS: N is above 0. Leave the old app running. | | |
| F2 | #92 | While the old app is still running, run `$A/RecallApp >/dev/null 2>&1 & sleep 15; ls $T/up \| grep -c db-backup; L 1m "another process still has it open"` | PASS: `0` backups, and the "another process still has it open" message in the log or in the test copy's menu or alert, so nothing changed. FAIL: a backup exists or an upgrade ran. Then run `$R quit` (or `pkill -f "$T/new.app/Contents/MacOS/RecallApp"` if it doesn't answer). | | |
| F3 | #92 | `$O/recall quit; $A/RecallApp >/dev/null 2>&1 & sleep 20; ls $T/up \| grep -c db-backup; $R status \| grep -E "Moments saved\|Backup\|Database"` | PASS: `1` backup, Moments saved is N or more, the `Backup:` line is shown, and there is no `Upgrading` line left. FAIL: no backup, or fewer moments than N. | Upgrade time and the menu's "Upgrading the database: N of M" line on a large database: here it is too small to see (see X1) | |
| F4 | #359 | `L 2m "free page scrub[a-zA-Z: ]*(\(checkpointBusy: [a-z]+\))?"`. Then `$R quit; $A/RecallApp >/dev/null 2>&1 & sleep 15; L 30s "free page scrub[a-zA-Z: ]*(\(checkpointBusy: [a-z]+\))?"` | PASS: exactly one `free page scrub: done(checkpointBusy: false)` after the first launch and `alreadyDone` after the second. FAIL: `failed`, no line, or `done` twice. Record `notEnoughSpace` if it shows up. | How long the VACUUM takes on a multi-GB database. A second Recall process writing during the VACUUM. Older copies on the SSD, in snapshots, in Time Machine, and in the 7-day upgrade backup. | |
| F5 | #92 | `$R status \| grep -E "Disk use\|Over budget"; $R retention run --dry-run \| grep -o "Disk use [^.]* budget"` | PASS: a `Disk use:` line with sizes per store and a total against the budget, and the dry run says `under the ... budget`. FAIL: no line, or an error. | Deletion when over budget, oldest video then oldest audio. That needs over 1 GB and media more than 24 h old. Also the growth projection (needs an hour of history) and the budget line in the menu (not built). | |
| F6 | #356 | `mkdir -p $T/lock && python3 -c 'import fcntl,time;f=open("/tmp/recall-mac/lock/recall.db-keys.lock","a");fcntl.flock(f,fcntl.LOCK_EX);time.sleep(90)' & sleep 1; time RECALL_DATA_DIR=$T/lock RECALL_KEYCHAIN_SERVICE=io.github.harsha0912.recall.macchk-lock $R capture; kill %1` | PASS: it exits with an error after about 30 s, and the message names `recall.db-keys.lock` and says it may be waiting on a Keychain prompt. FAIL: it hangs past 40 s, or succeeds without waiting. | The real holder being a Keychain read stuck on a password prompt | |

Run `$R quit`.

## 7. Settled by CI or code-only (no Mac step in this sitting)

| PR | "Not proven" item | Where it stands |
|---|---|---|
| 351 | Not compiled locally | macOS CI `build-lint-test` passed on 6b94d59. Behaviour: C2a and C2b. |
| 354 | Ran on Linux python3, not on the macOS runner. Comments in `$(cmd)` nested in `$(( ))` not checked | macOS CI passed on 0668e9a (CI runs the check). The nested case doesn't occur in the repo: left as is. |
| 355 | Not compiled. Assumes `Process` closes the stdin read end (EPIPE) | macOS CI passed on e01cff8. The test passes by either path, the failed write or the timed-out read. No Mac step. |
| 356 | Not compiled. Second fd, not a second process | CI passed on 12d4beb. F6 covers two processes. |
| 358 | `stop()` waits for queued saves. The synchronous save blocks a pool thread. The audio saver isn't changed | CI passed on e07a790. B6, B7 and B8 cover the app answering and quit. The audio saver goes to the follow-up list (code-only, our side). |
| 359 | Timing on several GB. App call untested. A concurrent writer. Older copies | F4 covers the app call. Timing: X1. Older copies stay out of reach (a documented limit). |
| 360 | Not compiled | CI passed on 7712a95. Nothing to check by hand. |
| 357 (open) | Not compiled. The real 10-minute run | CI in progress on ba1a376. G1 is the real run. |
| 361 (open) | Not compiled | CI in progress on 4fff032. JSON shape is unit tested. B1 hits the server only lightly. |
| 362 (open) | Not compiled. The new `RecallTestSupport` target and import order | CI in progress on d4d6fd6. Nothing to check by hand. |
| 363 (open) | The root cause of the one failed run. `keyNotAccepted` not forced | CI passed on a7c9395. It can't be reproduced on demand. Watch for the new `SQLite error N` message in CI and logs. |

## 8. Optional, outside the 60 minutes (benchmark side)

| ID | From | Steps | Pass if | Result |
|---|---|---|---|---|
| X1 | #92, #359 | `cd $T/src-new && RECALL_UPGRADE_BENCH=$T/upgrade.json swift test -c release --filter upgradingAHundredThousandMomentsIsTimedWithItsBackup && jq '{upgradeSeconds,databaseBytesBefore,backupBytes}' $T/upgrade.json` | Record the release upgrade time for 100,000 made-up moments (debug build: 30.1 s). VACUUM time on a large database needs a small bench addition (our side, code-only), because this test deletes its folder. | |

## 9. Cleanup (3 min)

| ID | Steps | Pass if | Result |
|---|---|---|---|
| Z1 | For each of `$T/data`, `$T/up` and `$T/lock`, run `RECALL_DATA_DIR=<folder> $R quit`. Then `pgrep -fl "/recall-mac/" \|\| echo none` | `none` | |
| Z2 | `for s in macchk macchk-up macchk-lock sleepcheck; do while security delete-generic-password -s io.github.harsha0912.recall.$s >/dev/null 2>&1; do :; done; done; security find-generic-password -s io.github.harsha0912.recall.macchk >/dev/null 2>&1 && echo LEFT \|\| echo gone` | `gone`. The production service `io.github.harsha0912.recall` (no suffix) is never named here. | |
| Z3 | Isolation check: `[[ $(stat -f '%m' "$HOME/Library/Application Support/Recall/config.json") == $(cat $T/prod-mtime) ]] && echo untouched` | `untouched`. If it changed, say so in the report, because the test reached production. | |
| Z4 | From the repo clone: `git worktree remove --force $T/src-new; git worktree remove --force $T/src-old; git branch -D macchk; rm -rf /tmp/recall-mac`. Remove Space 2. Set Appearance back. | Nothing is left under `/tmp/recall-mac` | |

## What this sitting still leaves unproven

- Power Nap or dark wake during an hour asleep (#91 step 5): needs an overnight run.
- Start at login and a late Keychain at login (#91 step 8): needs the installed app, which the isolation rule puts out of scope.
- Upgrading and VACUUM on a real multi-GB history (#92, #359): only made-up data in X1. A real-data run needs Harsha to agree to it and is not part of this checklist.
- Storage-budget deletion order on a full folder, and the growth projection (#92).
- The Silero speech check against a real microphone in a quiet room (#92 #36): G1 only covers music.
- Touch ID and other system prompts (#281). Secrets in windows opened already scrolled (#351).
