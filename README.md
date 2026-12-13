# Recall

Recall records what is on your Mac's screen and what you hear, so you can search it later. It is free and open source, runs on Apple Silicon, and keeps everything on your Mac. There are no accounts, no cloud, no telemetry and nothing to pay for.

It is a self-hosted alternative to [Screenpipe](https://github.com/screenpipe/screenpipe). We wrote it from scratch in Swift. DECISIONS.md explains why; newer decisions are in `docs/decisions/`.

## Status

Milestones 1 and 2 are merged. A menu bar app records screen text, audio and a video of the screen, turns speech into text with speaker names, and indexes everything for search by words and by meaning. You can search in the native search panel, from a terminal, on the search page in your browser (`recall ui`), or from other programs through a local REST and MCP server.

## What Recall records

Recall records four things while it is not paused:

- **Screen text.** Every 2 seconds it reads the window in front through the Accessibility permission: the app, the window title, the text and, in a browser, the page address. It saves a new moment only when something changed.
- **Microphone audio**, whenever Recall is not paused. Only stretches with speech are saved, each with the second before it.
- **System audio**, what your Mac plays, only while call mode is on (`recall call-mode on`). That is the other side of a call. The two streams are saved separately and never mixed.
- **Screen pixels.** The visual record keeps an encrypted video of each display. It is on by default. To keep only text, set `"visualRecord": {"enabled": false}` in `config.json`, or untick "Visual record" in the menu.

Audio becomes text with speaker labels, on the Mac. Screen text and transcripts are indexed for search by meaning too.

What Recall never records:

- Password managers, Keychain Access, and a short list of banking and health sites. You can add your own apps and sites (see "Settings").
- Private browser windows whose title says "Private Browsing", "Incognito" or "InPrivate", in the window list or in the title Accessibility reports, and every Tor Browser window. Setting `"recordPrivateWindows": true` in `config.json` turns this rule off; see "Record private windows".
- A browser page whose address Recall cannot read, because it cannot check that page against the blocked sites.
- Password fields, the mouse pointer, and Recall's own menus and windows.

Before saving text, Recall masks card numbers, API keys, private keys and passwords as `[REDACTED:card]` and so on. Transcripts go through the same masking. Video cannot be masked: a secret visible in an app that is not excluded ends up in the video. "Known limits" has the details.

Nothing is sent anywhere unless you connect Claude Code or Claude Desktop, which then send Recall's answers to Claude. The only downloads are the speech and meaning search models from Hugging Face, the first time they are needed, with no account.

## Install

You need an Apple Silicon Mac. Recall runs on macOS 14 or newer, and meaning search needs macOS 15 or newer. On macOS 14, search is keyword only.

Building needs Xcode 26 or newer, because the package needs Swift 6.2 (`swift-tools-version: 6.2` in `Package.swift`). Xcode 26 itself needs macOS 15.6 or newer, so you build on a newer macOS than the oldest one Recall runs on.

```sh
git clone https://github.com/Harsha0912/recall.git
cd recall
scripts/install.sh
```

The script builds Recall.app, copies it to `~/Applications` and links the `recall` command into `~/.local/bin`. It never uses sudo. If `~/.local/bin` is not on your PATH, it prints the line to add to `~/.zshrc`. At the end it prints the permission steps.

- `--prefix /Applications` installs for every user of the Mac, if you can write there.
- `--app path/to/Recall.app` installs a build you already have instead of building.
- `--bin-dir DIR` puts the `recall` link somewhere else.
- `--force` quits a running copy, replaces it and opens it again.

Then run `open ~/Applications/Recall.app`. An icon appears in the menu bar, and on the first launch a welcome window walks through the three permissions.

### Upgrade

Pull and run `scripts/install.sh` again. If Recall is running from the install folder, the script stops and asks you to quit it. With `--force` it quits Recall the same way its Quit menu item does, replaces it and opens it again.

Quit Recall, and any `recall` command that is still running, before you start a new build. Some upgrades change the database layout. The first new Recall program to open the database does that change, and it will not start while an older program still has the file open: it stops with "another process still has it open" and changes nothing. Recall.app shows the same message in the menu.

Before it changes the layout, Recall checkpoints `recall.db` and copies it, with `-wal` and `-shm` if they are there, to `recall.db-backup-YYYYMMDD-HHMMSS` in the same folder. The copy is still encrypted with the same key. If the copy fails, for example because the disk is full, Recall changes nothing and stops with a message saying how much space it needs. The retention run deletes each backup once it is 7 days old, and `recall status` shows the backups until then. To go back, quit Recall, put an older build back, and rename the backup to `recall.db` (delete `recall.db-wal` and `recall.db-shm` first).

While the upgrade runs, the menu says "Upgrading the database: N of M moments" and recording starts when it finishes. `recall status` prints the same line, and other `recall` commands wait for the upgrade and say so. On this Mac the upgrade to shared text blocks took 30 seconds for 100,000 made-up moments of about 3,000 characters each (a 1.2 GB database, so a 1.2 GB backup), measured with a debug build; a release build is faster.

### Why the signing step matters

macOS remembers two things about Recall: the permission switches, and which programs may read Recall's keys in your Keychain. It recognises Recall by its bundle ID and code signature, not by where the file sits. The build script signs with your "Apple Development" certificate, and that signature stays the same every time you rebuild, so every grant survives an upgrade.

If you have no such certificate, the script signs "ad hoc" and prints a warning. Then every rebuild looks like a brand new app: the Keychain asks for your password and each permission switch has to be turned off and on again. To get a free certificate, open Xcode, go to Settings, Accounts, sign in with your Apple ID, then Manage Certificates, +, Apple Development. To pick a different certificate, set `RECALL_SIGN_IDENTITY` to its name or hash before running the script.

### Build without installing

`scripts/build-app.sh` builds and signs `build/Recall.app` with the `recall` command inside it, and installs nothing. `scripts/install.sh` runs it for you. CONTRIBUTING.md shows how to build and test while you work on the code.

Use the `recall` inside Recall.app, not `swift run recall`. The `swift run` copy is not signed like the app, so the Keychain asks for your password before it can open the database.

## Grant permissions

| Permission | What Recall does with it | Without it |
| --- | --- | --- |
| Accessibility | Reads the text on your screen so you can search it | No screen text |
| Screen & System Audio Recording | Keeps the visual record and records the other side of calls | No visual record, no call audio |
| Microphone | Records your voice | No microphone audio |

Each step in the welcome window has a button that asks macOS or opens the right page of System Settings. A step turns green once its switch is on. "Connect" in the Connect to Claude Code row runs the `claude mcp add` command for you, as `recall connect` does. It looks for `claude` on the app's PATH, in `~/.local/bin`, `~/.claude/local`, `/opt/homebrew/bin` and `/usr/local/bin`. If it cannot find or run it, it copies the command and shows it in the window, ready to paste into Terminal. The first time Claude Code wants a Recall tool, it asks; choose Allow. The command first removes an older `recall` entry, so connecting again after a reinstall points Claude Code at the new app. On the first launch Recall stays paused until you click "Start recording". The window then says Recall is recording, names the last app and window it saw once you switch to another app and back, shows the search shortcut, and offers **Open search**. That button opens the same search panel as the menu and shortcut. If you skip or close the window, it stays paused until you choose Resume recording in the menu. A missing permission only turns off that part of Recall. The window comes back only if a permission you had not skipped goes missing. "Request permissions…" in the menu's Settings submenu asks again at any time, and `recall permissions` lists the steps.

Screen Recording takes effect after macOS quits and reopens Recall. If Recall is not in the Accessibility list, click +, pick Recall.app and turn it on.

### Start at login

Turn on "Start Recall when I log in" in the welcome window, or run:

```sh
recall login-item status
recall login-item enable
recall login-item disable
```

This uses Apple's `SMAppService`, so Recall shows up in System Settings, General, Login Items. Sometimes macOS wants you to approve it there first. Then `status` says `requires-approval` and Recall opens that page for you. Use the `recall` that install.sh linked. A copy outside Recall.app, such as `swift run recall`, cannot change the login item and says `not-found`.

## The menu bar

The menu bar icon is a ring with an arrow going back round it. The mark inside shows what Recall is doing:

| Inside the ring | Meaning |
| --- | --- |
| A dot | Recording |
| Two bars | Paused by you |
| A padlock | Paused because the screen is locked |
| `!` | Needs the Accessibility permission |
| An X | Stopped with an error |
| Three small dots | Starting |

A small phone next to the icon means call mode is on. Hover over the icon to read the state in words.

When the menu bar is full, macOS moves icons it has no room for behind « at the left of the status icons, and draws nothing for them. A full-screen app hides the whole bar. Recall notices when its icon is not showing: `recall status` then has a "Menu bar" line saying where to look, and the welcome window says the same. Everything in the menu that changes what Recall does also has a command:

```sh
recall pause                   # and recall resume
recall call-mode on            # or off
recall server on               # or off: the Local server (search page) switch
recall login-item enable       # or disable: Start at login
recall quit                    # Quit Recall
```

`recall quit` asks the running app to quit, the same as the menu item, and waits up to 20 seconds for it to finish saving.

The menu has:

- **Open search…** opens the native search panel. Press Control-Option-Command-F from any app to bring the same panel to the front. Search works with the local server off and leaves its setting alone.
- Connect to Claude Code…, which shows the `claude mcp add` command for this Mac (see "Use Recall from Claude Code or Claude Desktop") and copies it for you to paste into Terminal.
- Pause recording, or Resume recording when paused.
- Pause for, a submenu with 15 minutes and 1 hour.
- Call mode (record system audio), a checkmark. Off by default.
- Visual record, a checkmark. Off means text only.
- Local server (search page), a checkmark. Off by default. It turns the local server on or off at once and saves the choice as `server.enabled` in `config.json` (see "Server and MCP").
- Delete recent, a submenu with the last 5, 15 or 60 minutes.
- A line for today, such as "Today: 6 apps, 14 web searches", updated once a minute (the number of moments saved until it is first read), and one status line per recorder.
- Settings, a submenu with Start at login, Request permissions…, Open Accessibility Settings… and Open data folder.
- Quit Recall.

Every switch except Local server goes through `control.json` in the data folder, so the menu and the `recall` commands always agree.

When the screen locks, the screensaver starts, or another user switches in, Recall stops screen text, audio and video, and starts again when you come back. It saves the open audio chunk and the 5-minute video file in progress first, the way quitting does, so nothing is thrown away. A pause you chose yourself stays on. When the Mac sleeps, Recall stops every recorder and starts them fresh on wake.

## Pause

Click the menu bar icon and pick "Pause recording", press Control-Option-Command-R in any app, or run `recall pause`. Screen text, audio and the visual record all stop within about a second. Pausing throws away the audio chunk and the 5-minute video file still in memory, and every saved audio chunk still waiting for transcription, clip and row included, because the minutes just before a pause may be private. "Resume recording", the same shortcut or `recall resume` starts them again.

The timed pauses under "Pause for" start recording again on their own when the time is up. The end time is saved in `control.json`, so if Recall quits during a timed pause, it starts paused and resumes on time. Any pause or resume you make, from the menu, a shortcut, `recall pause`, `recall resume` or `POST /v1/control`, cancels the timer, so an old timer never resumes over a pause you chose. Quitting Recall from its menu stops everything too.

```sh
recall pause                 # stop all recording
recall resume                # start again
recall call-mode on          # also record system audio, the other side of a call
recall call-mode off         # microphone only (the default)
```

Control-Option-Command-C turns call mode on or off, Control-Option-Command-F opens the search panel, and Control-Option-Command-K copies context for Claude, from any app. The shortcuts need no permission. "Settings" shows how to change them.

## Delete recent history

The menu's Delete recent submenu (the last 5, 15 or 60 minutes, or the last day) asks first, then says what it removed. From a terminal:

```sh
recall delete --last 15m         # says what it would do, deletes nothing and exits with an error
recall delete --last 15m --yes   # deletes screen text, transcripts, audio, video and vectors
recall delete --last 1d --yes    # deletes the last 24 hours
```

`--last` takes any whole number of minutes (`m`), hours (`h`) or days (`d`), up to a week. A recording that only partly falls in the range is deleted whole.

Recall.app holds some recordings in memory before it saves them: the audio chunk in progress, chunks waiting for transcription, and the 5-minute video file in progress. A delete drops those first, then deletes what is saved, so the deleted minutes cannot be saved a moment later.

- The menu does both steps inside the app.
- `recall delete` runs in another process. If Recall.app is running with the same data folder, the command asks it through `control.json` to drop what it holds, and waits up to 3 seconds for the answer in `app-status.json`. Then it prints "Recall.app dropped the audio and video it held in memory." and deletes.
- If Recall.app is not running, nothing is in memory and the command deletes straight away.
- If the app runs but does not answer within 3 seconds, the command still deletes what is saved, and prints a warning that the app did not confirm. Audio or video the app saves from memory after that point can survive the delete. Run `recall pause`, run the same `recall delete` again, then `recall resume`.

A chunk that is being transcribed at that moment still finishes. If its audio was deleted, its transcript is not saved.

After the rows are gone, Recall also clears the deleted words out of the search indexes and the database's WAL file. "Known limits" says what that does and does not reach.

Old audio and video are also deleted automatically, at launch and every 6 hours: audio after 30 days, video after the tier's limit (7 or 14 days, see "Settings"). Screen text and transcripts are deleted after 90 days (`storage.textRetentionDays`). To run it now:

```sh
recall retention run --dry-run   # says what it would delete
recall retention run
```

`recall status` shows the last run.

## Search

```sh
recall search budget                                         # hybrid: words and meaning together
recall search 'meet*' --mode keyword --app Safari            # * matches the start of a word; quote it in zsh
recall search "when does my plane leave for New York"        # finds "SFO to JFK" by meaning
recall search "teeth cleaning" --mode meaning --since 7d     # meaning only
recall search "the launch date" --kind audio --speaker me    # only what you said
recall search invoice --since yesterday --until today --limit 5 --json
recall search github.com                                     # punctuation inside a word is fine
recall status                                                # data folder, moment count, what the app is doing
recall status --tables                                       # bytes per database table and row counts, no text
```

- `--mode` is `hybrid`, `keyword` or `meaning`. Hybrid is the default once the meaning model is downloaded. Before that, search runs keyword only and prints one line saying why. `--mode meaning` without a model is an error. In keyword mode every word must match.
- `--kind` is `screen`, `audio` or `all`. `--app` only applies to screen text and `--speaker` only to audio, so either one alone leaves the other kind out. With both, screen text is searched by app and audio by speaker, and the results are merged.
- `--since` and `--until` take `30m`, `2h`, `3d`, `today`, `yesterday` or a date like `2026-11-28`. An impossible date such as `2026-02-31` is an error.
- Each result shows its kind, its time, and the app, window and URL (screen) or the speaker (audio).

Before anything is recorded, `recall search` prints "No recordings yet." and creates nothing.

`recall context` prints a short note (at most 1.3 KB, under 600 tokens) of the windows and web searches from the last 30 minutes, newest first, with no screen text. Above them it names up to 3 work sessions from the last 4 hours, newest first, each with its start and end time and a name made from the window titles. When the last 4 hours have none, it names the sessions of the last day with activity instead. Between the sessions and the recent lines it lists up to 3 topics you searched for in the last 3 days, each with how many searches and the last day. Untitled windows and search result pages (the search line already says what was searched) are left out, and when older lines do not fit, the last line says how many were left out: the same note Claude gets from `get_current_context`. Paste it into any chat. `--last 20m` or `--last 2h` changes the span, up to a day. In the menu bar app, Control-Option-Command-K (or "Copy context for Claude" in the menu) copies that note to the clipboard, and the menu bar icon blinks once.

`recall status` shows two different permissions. "Recall app" is what the menu bar app last reported in `app-status.json`, including all three of its permissions. "This terminal" is the Accessibility permission of the terminal you typed the command in, which is what `recall capture` uses.

You can also capture screen text from a terminal with `recall capture --once` or `recall capture --interval 5`. In a terminal, macOS checks the terminal app's Accessibility permission, not Recall's, so add your terminal to the same list if you want this.

### Meaning search

Meaning search finds text that means the same thing in other words. The first time Recall.app runs, it downloads one small open model from huggingface.co: [potion-base-8M](https://huggingface.co/minishlab/potion-base-8M) (31 MB, MIT) on the light tier, [bge-small-en-v1.5](https://huggingface.co/BAAI/bge-small-en-v1.5) (134 MB, MIT) on the heavy tier. No account, no token. `"transcriptionTier": "light"` in `config.json` picks the small model on any Mac. `recall search` never downloads anything.

```sh
recall index status    # how much is indexed, which model
recall index run       # index everything now; downloads the model if the app has not yet
```

The app indexes new screen text and transcripts in the background, about a minute after they stop changing. It waits while your Mac is on battery below 30%. The vectors sit inside the encrypted database, and deleting history deletes them too.

To check the models on your own Mac (this downloads both):

```sh
RECALL_LIVE_EMBEDDINGS=1 swift test --filter LiveMeaningSearch
```

## Transcripts and speaker labels

Recall turns recorded audio into text on the Mac with NVIDIA's Parakeet TDT 0.6B v2 (English), run by [FluidAudio](https://github.com/FluidInference/FluidAudio) on the Neural Engine, and labels who spoke with FluidAudio's speaker models. Both tiers use the same speech model. `"audio": {"multilingual": true}` in `config.json` switches the app to Parakeet v3, which knows 25 European languages but is weaker in English. The models download once from Hugging Face on first use, about 490 MB, into `~/Library/Application Support/FluidAudio/Models`.

Audio is cut into chunks of about 30 seconds. Each chunk is saved as an encrypted AAC file and then transcribed. A chunk that is plainly silent is not saved. Nothing inside a chunk is ever cut out.

```sh
recall transcript                                 # what was said in the last 30 minutes
recall transcript --since 2h --speaker Me         # only what you said
recall transcript search budget                   # find words in everything said
recall transcribe meeting.m4a                     # who said what, with times from the start of the file
recall transcribe meeting.m4a --json              # the same as JSON
recall transcribe meeting.m4a --save              # also store it, so `recall transcript` finds it
recall transcribe meeting.m4a --chunk-seconds 30  # feed it in 30 s chunks, the way the app does
recall transcribe meeting.m4a --multilingual      # Parakeet v3
recall transcribe --pending                       # transcribe recorded audio that has no text yet
```

On the microphone the first voice is "Me". Other voices are "Speaker 2", "Speaker 3" and so on, on system audio "Speaker 1" onwards. Names start over when the app restarts.

On the heavy tier, Recall labels each stretch of speech again with a slower, more accurate pass when the stretch ends (a pause, 10 minutes, or recording stops), so a name can change up to 10 minutes after it was said. The light tier skips that pass and keeps the live names, because the pass peaked near 1.1 GB of memory on the M5 Max.

Transcripts go through the same masking as screen text, and card numbers read out digit by digit ("four two four two ...") are masked too. Numbers said in pairs and passwords spelled letter by letter are not caught.

If the model cannot download, or the Mac is offline, the audio stays saved and `recall transcribe --pending` catches up later.

### Test audio from a terminal

Record a few seconds and listen to a clip:

```sh
recall audio record --seconds 10 --stream mic        # mic, system or both
recall audio export 3 --out clip.m4a                 # the id comes from the record output
```

`record` prints one line per saved clip. It keeps only chunks with sound in them; add `--keep-silence` to test a microphone in a quiet room. The exported file is not encrypted, so delete it when you are done. Both commands take `--data-dir`, and `--keychain-service <name>` keeps the keys of a throwaway test apart from your real ones. Run them from the `recall` inside Recall.app or from a terminal that has the Microphone permission.

To run the real speech model locally: `RECALL_LIVE_ASR=1 swift test --filter "LiveTranscription|LiveDiarizerMemory"`.

## Visual record

Recall keeps the screen's pixels next to the text, so you can see what a past moment looked like. Text is still what search reads. The video is a record you look up by time.

To see the screen at the time of a search hit, copy the hit's time into `recall frame`:

```sh
recall search invoice                               # 2026-11-28 14:03:05  Safari | ...
recall frame --at "2026-11-28 14:03:05" --out frame.png
recall frame --at 10m --out frame.png               # ten minutes ago
recall frame --moment 4211 --out frame.png          # the first frame linked to a moment id
```

The PNG is written readable by you only.

What it records:

- One video per display, in files of 5 minutes, encoded with the Mac's hardware HEVC encoder and encrypted with the media key before they touch the disk.
- A frame only when the picture changed (at least 0.1% of the screen), at most 1 frame a second on the heavy tier and 1 every 2 seconds on the light tier. A blinking cursor or the menu bar clock does not count. When nobody has touched the keyboard, mouse or trackpad for 30 seconds, macOS is asked for at most 1 frame every 5 seconds, until you touch the Mac again. The window check behind the privacy rules then runs once a minute instead of every 2 seconds, or sooner when a frame is waiting, a window Recall has not checked shows up, or an app opens.
- Never the pointer, never Recall's own menus, never an app on the exclusion list, and never a window whose title marks it as private. These are left out of the capture itself, not blurred later. `recall visual check-exclusion` shows a magenta square for a second and checks, inside the square only, that the filter removes it two ways: by leaving out the process that owns it, and by leaving out a window whose title marks it private. It builds the filter with the same code as the recording. The check proves the filter removes a window Recall has chosen to leave out. It does not prove that Recall recognises a real private browser window, because that choice reads the browser's Accessibility title and the check's own window is not a browser.
- No frames while a private window, a blocked site, or a browser page whose address Recall cannot read is in front. `recall status` says so on the visual record line, naming only the app, for example "skipping frames while a private or blocked window of Google Chrome is in front, since 2:14 PM (12 min skipped today)". The total counts the gaps between dropped frames, at most 10 seconds each, and starts again at midnight.
- A browser window stays in the video only when the last check read it through Accessibility: its address, an allowed site, and a window title without a private marker. Chrome puts "(Incognito)" only in the title Accessibility reports, not in the window list, so Recall reads that one. Every other browser window is left out on every display, in front or not: private windows, blocked sites, pages whose address or title it could not read, new windows not checked yet, and windows not on screen. `recall status` says so on the visual record line, by app and kind only, for example "leaving out of the video a private window in Google Chrome".
- Each frame waits in memory until a check that started after it has passed, 2 to 5 seconds. A check that finds a newly left-out window drops the waiting frames and 2 seconds more, and a new browser window drops the frames from 1 second before it opened until the filter has caught up.

Pause and delete throw away the 5-minute file in progress. Quitting, or switching to text only, saves it. Without the Screen Recording permission, `recall status` shows "Visual record: needs Screen Recording permission" and screen text keeps working.

## Nightly digest

Once a day Recall can write a one-page recap of an earlier day, `digests/YYYY-MM-DD.md.enc` in the data folder, encrypted with the media key like audio and video. A local open model writes it: Qwen3 8B, run by llama.cpp on the Mac's GPU. Nothing is sent anywhere. Claude reads it through the `get_digest` MCP tool, which decrypts the file when it exists and otherwise returns the rule-based recap of that day's apps and windows.

The digest has four parts, always in this order: a summary, the day by project, conversations, and open loops (things that look unfinished or promised). Its last line says a local model wrote it.

It is off by default, and only for Macs on the heavy tier (16 GB of memory or more). To turn it on, add this to `config.json`:

```json
{"digest": {"enabled": true, "hour": 3}}
```

Within a minute the app starts downloading the model, 5.0 GB from huggingface.co, once, after checking that the disk has 7 GB free. `recall status` shows how far it is ("waiting for the model download (5.0 GB, 42% done)"). A failed download is tried again after 1, 2, 4 and 8 hours, then not on its own any more; `recall digest` tries once more by hand. Turning the digest off stops a download in progress.

From `hour` on (0 to 23, default 3), the app writes the digest of each of the last 3 days that has none, newest first. A Mac that sleeps at night does not run it at 3: it catches up at the next wake or launch after that hour, which usually means in the morning while you work. It then uses the GPU for 25 to 40 seconds and about 6 GB of memory, at background priority.

It waits while call mode is on, on battery below 50 %, and while Recall is deleting or cleaning up. Turning call mode on while it runs stops the model process within about a second (the time the app takes to see the switch); that day is not saved and is tried later. A day with nothing recorded gets no file and never starts the model. A day that failed is tried once more, and then left alone.

To write or read one by hand:

```sh
recall digest                             # write yesterday's, and print where it went
recall digest --day 2026-12-11            # write a given day
recall digest --day 2026-12-11 --force    # write it again even if the file exists
recall digest --show --day 2026-12-11     # decrypt and print it
```

`recall digest` refuses today and later days unless you add `--force`, and the app writes such a day again once it is over. Only one model process runs at a time: if the app is writing a digest, `recall digest` says so and stops.

`recall status` has a Digest line: off and why, waiting for the download, the last day written, and the last failure in plain words. The menu says nothing about the digest unless it failed in the last two days.

What it reads and what it does not:

- It reads app names, window titles and transcripts of that day from the encrypted database. These are already redacted, and they never include excluded apps or blocked sites, because Recall never saved those. It does not read screen text, video or audio.
- At most 12,000 characters of a day go to the model, by hour, and fewer when they do not fit the model's 8,192 tokens, as with Chinese or Japanese text. The cut part is left out of the digest.
- Text in window titles and calls is passed to the model as data. A page titled like a chat instruction does not become one.

To keep a plain Markdown copy for other apps, name a folder: `"digest": {"plainTextFolder": "~/Digests"}`. Each digest is then also written there as `YYYY-MM-DD.md`, readable by you only. Recall leaves the folder’s existing permissions and unrelated files alone, and refuses to replace a file it did not export. Filesystems that cannot store ownership metadata cannot receive plain exports. "Known limits" says what that costs.

The model is in `~/Library/Application Support/Recall/models/Qwen/Qwen3-8B-GGUF` (`RECALL_MODELS_DIR` moves it). To remove it, turn the digest off, quit Recall and delete that folder. `scripts/uninstall.sh --delete-data` removes it only when it is inside the data folder, which is the default.

Deleting recent history removes each affected day’s encrypted digest and its verified plain export. Recall leaves edited, copied or unverifiable files alone and warns when a possible export remains at the expected path. Recall stops writing digests automatically for those days. Deleting 5 minutes of today means no digest of today. The delete report names those days. `recall digest --day ... --force` writes one by hand from what is left.

What it costs, measured on made-up days ("Nightly digest model" under Benchmarks has the numbers): 5.0 GB of disk for the model, about 6.4 GB of memory while it runs (most of it the model file mapped into memory), and 25 to 40 seconds a day on an M5 Max. The model process starts only for the digest and quits right after.

A model can state things that are wrong, merge two people, or miss what mattered. Check the moments before you rely on a digest.

## Settings

Settings live in `config.json` in the data folder. `recall config path` prints where it goes, and `recall config show` prints every setting in effect. Every key is optional. Quit and reopen Recall after editing.

```json
{
  "excludedBundleIDs": ["com.example.MyBankApp"],
  "excludedHosts": ["mycreditunion.org", "myclinic.example"],
  "captureIntervalSeconds": 2,
  "transcriptionTier": "auto",
  "visualRecord": {"enabled": true, "resolutionScale": 0.5, "maxFramesPerSecond": 0.5, "retentionDays": 7},
  "audio": {"retentionDays": 30, "multilingual": false},
  "storage": {"budgetGB": 50, "deleteOldTextWhenFull": false, "textRetentionDays": 90},
  "server": {"enabled": false, "port": 3939, "allowedOrigins": []},
  "hotKeys": {"pause": "ctrl+opt+cmd+R", "callMode": "ctrl+opt+cmd+C", "search": "ctrl+opt+cmd+F", "context": "ctrl+opt+cmd+K"},
  "digest": {"enabled": false, "hour": 3, "plainTextFolder": null}
}
```

- `excludedBundleIDs` and `excludedHosts` are added to the built-in lists, never instead of them. A site also covers its subdomains. To find an app's bundle ID, run `osascript -e 'id of app "App Name"'`.
- `recordPrivateWindows` is false unless you set it. Set `"recordPrivateWindows": true` to record private browser windows (Incognito, Private Browsing, InPrivate, and Tor Browser and Mullvad Browser) like any other window: screen text, video and, in call mode, system audio. "Record private windows" below says what else changes. `recall status` and the Recall menu say which mode is on. Quit and reopen Recall after changing it.
- `captureIntervalSeconds` is how often screen text is read. The default is 2, the smallest allowed is 0.5. When nobody has touched the keyboard, mouse or trackpad for 30 seconds and the front window's text did not change, Recall reads it every 10 seconds instead, until the text changes or you touch the Mac.
- `transcriptionTier` is `auto`, `light` or `heavy`. It picks the defaults in the table below. `auto` means light under 16 GB of memory and heavy otherwise.
- `visualRecord.enabled` turns the visual record off (text only) when false. `resolutionScale` is 0.1 to 1, `maxFramesPerSecond` 0.1 to 5, `retentionDays` 1 to 3,650.
- `audio.retentionDays` is how long audio files are kept, 1 to 3,650 days. Their transcripts stay. `audio.multilingual` set to true runs Parakeet v3 instead of v2 in the app.
- `storage.textRetentionDays` is how many days screen text and transcripts are kept, 1 to 3,650. The default is 90. The retention job deletes older text, its search index entries and its meaning vectors.
- `storage.budgetGB` is the most disk Recall may use, 1 to 100,000 GB. The default is 50 GB on the heavy tier (this Mac) and 20 GB on the light tier. Without the setting, the budget also shrinks on a Mac that is short of space: it is at most a quarter of the free disk plus what Recall already uses, and never under 1 GB. With 15 GB free and Recall using 3 GB, that is 4.5 GB. `recall status` shows the budget in use. When the retention job (at launch and every 6 hours) finds the data folder over it, it deletes the oldest video, then the oldest audio, until it is under. It never deletes the last 24 hours of video and audio, or audio that is not transcribed yet. Text goes only when `storage.deleteOldTextWhenFull` is true, oldest first, and also never from the last 24 hours. If deleting old video and audio cannot bring the folder under the budget and text is kept, the job deletes nothing and says so in its summary and in `recall status`, with what to change. Recording does not stop because of the budget.
- `server` turns on the local server in the menu bar app. "Server and MCP" explains it.
- `digest` turns on the nightly digest and sets the hour it may start, 0 to 23. `plainTextFolder`, a full path or one starting with `~/`, also keeps a plain Markdown copy of each digest there; it is unset by default. Heavy tier only. "Nightly digest" explains it. The app reads this key within a minute, without a restart.
- `hotKeys` changes the four shortcuts: pause, Call mode, opening the search panel, and copying context for Claude. A shortcut is one letter or digit plus at least one of `ctrl`, `opt` and `cmd` (`shift` is allowed too). Set one to `""` to turn it off. If another app already owns it, `recall status` says "not registered" next to it, and the menu item still works.

If the file has a typo, an unknown key or a number out of range, Recall stops with an error naming the file instead of ignoring it.

What the tier changes:

| Setting | light | heavy |
| --- | --- | --- |
| Visual record resolution | 0.5 | 0.5 |
| Visual record frames per second, at most | 0.5 | 1 |
| Video kept for | 7 days | 14 days |
| Audio kept for | 30 days | 30 days |
| Screen text and transcripts kept for | 90 days | 90 days |
| Storage budget | 20 GB | 50 GB |
| Second, offline speaker label pass | off | on |
| Meaning search model | potion-base-8M | bge-small-en-v1.5 |
| Nightly digest | not available | Qwen3 8B, when turned on |

### Record private windows

By default Recall leaves private browser windows out of everything. With `"recordPrivateWindows": true` in `config.json`:

- Private windows are recorded like any other window. Nothing checks for a private mark any more, so windows of ordinary apps also no longer wait for their title to be read before they appear in the video.
- Apps in `excludedBundleIDs` and the built-in list are still left out of text, video and audio. To keep Tor Browser or Mullvad Browser out, add `org.torproject.torbrowser` or `net.mullvad.mullvadbrowser` there.
- Blocked sites are still left out of screen text and video, in private windows too, and they still silence system audio whenever Recall can read the window's address.
- In call mode, a browser window that is not on screen, for example on another Space, no longer silences system audio. Recall cannot read such a window, and with the setting off it has to assume the window might be private, so a browser call was silenced whenever a browser window sat on another Space. The cost: a blocked site playing sound in a window Recall cannot read is recorded while call mode is on.
- A browser window on screen whose address could not be read still silences system audio while that browser plays, and without the Accessibility permission system audio stays silenced, as before.
- Redaction of secrets is unchanged.

## Where your data lives

Everything Recall records is in `~/Library/Application Support/Recall`, readable by you only. An older install that already keeps its history in `~/Recall` goes on using it, unless that folder is a git checkout. To use a different folder, set `RECALL_DATA_DIR` or pass `--data-dir` to the CLI.

- `recall.db`, with `recall.db-wal` and `recall.db-shm` next to it, is a SQLCipher database with the screen text, transcripts, the meaning search vectors, and the list of audio and video files. Every page of the file is encrypted with a random 256-bit key. Recall merges `recall.db-wal` into `recall.db` about every megabyte of writes and trims it back to 1 MB, so it stays around that size.
- `media/audio/` and `media/video/` hold the recordings, one folder per day, encrypted with a second key.
- `config.json` is your settings, if you made one.
- `control.json` holds the pause, call mode and visual record switches, and the delete requests from `recall delete`.
- `app-status.json` is what the menu bar app last reported, for `recall status`.
- `digests/YYYY-MM-DD.md.enc` are the nightly digests, if you turned them on, encrypted with the media key. `recall digest --show --day YYYY-MM-DD` prints one.
- `digest-status.json` holds the digest's last day written, last failure, the days you deleted from, and download progress, for `recall status`. `digest-status.json.lock` and `digest-worker.lock` are empty lock files.
- `onboarding.json` remembers which permissions you skipped in the welcome window.
- `server-token` is the local server's token.
- `recall.db-keys.lock` and `recall.db-schema.lock` are empty files. Two Recall programs that start at the same moment lock them, so only one makes a key or upgrades the database at a time.
- `recall.db-backup-YYYYMMDD-HHMMSS` is a copy of `recall.db` made just before an upgrade changed its layout, encrypted like the original. The retention run deletes it after 7 days.
- `recall.db-upgrading.json` exists only while an upgrade runs. It holds how far the upgrade is, for `recall status`.
- `recall.db-purge-pending` is an empty file that appears when a delete removed text from search but could not finish scrubbing the database file. The app retries every 5 seconds, and the next delete or retention run tries too. The file goes away when the scrub finishes.

Outside that folder:

- Two items in your login Keychain, service `io.github.harsha0912.recall`: "Recall database key" (account `database-key`) and "Recall media key" (account `media-key`). If `RECALL_KEYCHAIN_SERVICE` is set, every Recall program uses that service name instead.
- The meaning search models and the digest model in `~/Library/Application Support/Recall/models` (`RECALL_MODELS_DIR` moves them).
- The speech and speaker models in `~/Library/Application Support/FluidAudio/Models`.

One catch about backups: the login keychain is an ordinary file, and Time Machine backs it up, encrypted with your login password. So a Time Machine backup holds both `recall.db` and its key, and someone with the backup and your login password could read your history.

If the database or the media files exist but their key is gone, Recall stops with an error instead of making a new key, because a new key can never open old files. Recall never replaces a saved key either: saving is add-only, and a program that loses the race to make a key reads the winner's.

Recall removes leftover files on its own: media files no recording points at (for example when deleting a file failed), half-written files from a crash, and decrypted playback copies in the temp folder. It does this at launch and with each retention run, and it never touches a file changed in the last 15 minutes.

ARCHITECTURE.md shows the order in which the privacy steps run.

## Server and MCP

Recall can answer other programs on this Mac: a REST API for scripts and an MCP server for AI assistants such as Claude Code and Claude Desktop. It listens on `127.0.0.1` only, so nothing on your network can reach it, and it only reads your history. The one exception is `POST /v1/control`, which can pause recording and turn call mode on or off.

The server in the menu bar app is off until you turn it on. Choose Local server (search page) in the Recall menu: the server starts at once, and the menu writes `"server": {"enabled": true}` to `config.json` so it stays on after a restart. Choosing it again stops the server and writes `false`. `recall server on` and `recall server off` do the same from Terminal: they write the setting, and a running Recall.app applies it within a second. You can also set it in `config.json` yourself:

```json
{"server": {"enabled": true, "port": 3939}}
```

Quit and reopen Recall after editing the file by hand; the port and allowed origins are read only at launch. `recall status` shows `Local server: listening on 127.0.0.1:3939`, or why it could not start (for example, another program already uses the port). To try it without changing settings, run it in a terminal instead:

```sh
recall server run              # until Control-C
recall server token            # where the token file is
recall server token --show     # the token itself
recall server rotate-token     # a new token; the old one stops working at once
```

Every request except `/v1/health` needs the token from `<data folder>/server-token`:

```sh
TOKEN=$(cat ~/Library/Application\ Support/Recall/server-token)
curl -H "Authorization: Bearer $TOKEN" "http://127.0.0.1:3939/v1/search?q=budget&since=today"
curl -H "Authorization: Bearer $TOKEN" "http://127.0.0.1:3939/v1/timeline?since=2h"
curl -H "Authorization: Bearer $TOKEN" -X POST -d '{"paused": true}' http://127.0.0.1:3939/v1/control
```

| Endpoint | Parameters |
| --- | --- |
| `GET /v1/health` | none, and no token. Returns `{"status": "ok"}` |
| `GET /v1/search` | `q` (required), `mode` (`hybrid`, `keyword`, `meaning`), `kind` (`screen`, `audio`, `all`), `app`, `speaker`, `since`, `until`, `limit` (20, at most 100) |
| `GET /v1/timeline` | `since`, `until`, `limit` (30, at most 1000). Screen text and speech, newest first |
| `GET /v1/transcript` | `since`, `until`, `speaker`, `limit` (500, at most 2000) |
| `GET /v1/digest` | `date` like `2026-11-28`. Reads `<data folder>/digests/<date>.md`; without one, a short recap of that day's apps, windows and searches |
| `GET /v1/searches` | `since`, `until`, `limit` (20, at most 100). What was typed into web searches, newest first, each search once at the time it was first made. The last 24 hours by default |
| `GET /v1/activity` | `since`, `until`, `limit` (20, at most 100). One entry per app, window and page with first and last seen, newest first, no screen text. The last 2 hours by default |
| `GET /v1/recording` | none. The contents of `control.json`, such as `paused` and `callMode`. An unreadable file counts as paused, as it does for recording |
| `POST /v1/control` | body `{"paused": true}`, `{"callMode": false}` or both |
| `POST /mcp` | MCP over HTTP, same token |
| `GET /v1/apps` | `limit` (100, at most 500). Names of apps with screen text, most recent first |
| `GET /v1/speakers` | `limit` (100, at most 500). Speaker labels, most recent first |
| `GET /v1/search/modes` | none. The search modes that work now, and why meaning search is off |
| `GET /v1/frames` | `since`, `until` (the last hour by default), `display`, `limit` (300, at most 1000). Frame ids and times, no pictures |
| `GET /v1/frame` | `id`, or `at` for the closest frame within 10 minutes, and `display`. One frame as a JPEG |
| `GET /v1/context` | `at` (required), `span` in seconds (60, at most 600). The screen text on screen at `at` and what was said `span` seconds either side |
| `POST /v1/ui/ticket` | none. A one-time link to the search page |
| `POST /v1/ui/session` | body `{"ticket": "..."}`, no token. Trades a ticket for the token, once |

Search on the server is the same search as `recall search`. `mode` defaults to `hybrid` and runs as keyword, with a note in the answer, until the meaning model is on disk. Until then `mode=meaning` is an error that names the modes you can use. The server never downloads a model; the app's indexer or `recall index run` does.

Times take `2026-11-28T14:30:00Z`, `2026-11-28`, `today`, `yesterday`, or `30m`, `2h`, `3d` ago. The timeline and transcript show the last hour when you leave out `since`. When a list is cut by `limit`, or by its budget of about 6 KB of entries a page, timestamps and labels included, the answer has `"hasMore": true` and the time to ask from next: `nextSince` for the transcript, and `nextUntil` for the timeline, which goes back in time. An unknown parameter is an error. Errors look like `{"error": {"code": "bad_request", "message": "..."}}`.

Requests from web pages are refused, except from the search page this server serves itself, and so is a `Host` header other than `127.0.0.1:<port>` or `localhost:<port>`. To let a page you are building call the server, add its origin: `"server": {"allowedOrigins": ["http://localhost:5173"]}`.

### Use Recall from Claude Code or Claude Desktop

The MCP server has six tools: `search`, `get_timeline`, `get_transcript`, `get_digest`, `get_web_searches`, which lists what you typed into Google, YouTube, GitHub and other search sites, each search once at the time it was first made, and `get_recent_activity`, which lists the apps, windows and pages you had in front, without their text. Claude Code can pass its working directory as `cwd` to `get_recent_activity` to list only the windows whose title or web address contains that folder's name. The assistant starts `recall mcp` itself; it does not need the menu bar server to be on. If you connect it before Recall has recorded anything, the tools answer that nothing was recorded in the data folder, which they name in quotes, when the server started; start a new assistant session once Recall.app has been running. Use the `recall` inside Recall.app: it is signed like the app, so it can read the database key without a Keychain prompt. The paths below assume Recall.app is in `~/Applications`, where install.sh puts it. If you installed somewhere else, use that path.

It also offers one prompt, `standup`, which hands the assistant the recap of one day (yesterday by default, or a `date` like 2026-11-28) and asks it to draft a standup update: what you did, what is next, and what is blocking you. In Claude Code it shows up as the slash command `/mcp__recall__standup`.

Claude Code:

```sh
claude mcp add --scope user recall -- ~/Applications/Recall.app/Contents/MacOS/recall mcp
```

`recall connect` runs that command for you, with the path of the `recall` you ran and your data folder, and prints it first. If Claude Code's `claude` is not on your PATH, it prints the command to paste instead. Run it through the `recall` link install.sh made, or Recall.app's own copy, so Claude gets the signed one.

Claude Desktop: open Settings, then Developer, then Edit Config, and add this to `claude_desktop_config.json`, with your user name in the path. Restart Claude Desktop afterwards.

```json
{
  "mcpServers": {
    "recall": {
      "command": "/Users/you/Applications/Recall.app/Contents/MacOS/recall",
      "args": ["mcp"]
    }
  }
}
```

To check that it worked, run `recall status --claude` after asking the assistant something. It names the assistant that last started `recall mcp`, when it connected and when it last called a tool, for example "Claude:        claude-code connected Dec 12, 2026 at 5:10 PM, last asked Dec 12, 2026 at 5:12 PM". Below that it prints today's receipt: how many times the assistant called each tool and how many bytes Recall sent back, for example "Claude asked 4 times today, about 1.2k tokens". The same line shows under Connect to Claude Code… in the menu. `recall mcp` keeps these values, and nothing else, in `claude-status.json` in the data folder: no text, titles or queries.

With a data folder other than the default, add `"env": {"RECALL_DATA_DIR": "/path/to/folder"}` next to `args`, or put `-e RECALL_DATA_DIR=/path/to/folder` before the `--` in the `claude mcp add` line.

If the menu bar server is on, Claude Code can also reach it over HTTP. This copies the token into Claude Code's settings, so run it again after `recall server rotate-token`:

```sh
claude mcp add --scope user --transport http recall-http http://127.0.0.1:3939/mcp \
  --header "Authorization: Bearer $(cat ~/Library/Application\ Support/Recall/server-token)"
```

## Search in Recall

Press Control-Option-Command-F to see recent moments. Type words you saw on screen or heard in a recording. Use **Search filters** to narrow results by time, source, app, or speaker. Select a result with the Up and Down arrows. Press Return to open it. Escape takes you back to the list. Press Escape there to close the panel.

Open a result to browse nearby frames or play the matching audio. Recent frames can take a few minutes to appear. Recall checks again while the result stays open. Some results have text only.

To avoid recording its own playback, Recall drops microphone and system audio buffers that overlap playback and the next half second. Anything you say during that gap is also lost.

## Search page

If you prefer a browser, run `recall ui` with the local server on (see "Server and MCP"). You can also start a temporary server in Terminal.

```sh
recall ui              # open the page from the server in Recall.app
recall ui --serve      # run a server in this terminal and open the page; Control-C stops it
recall ui --no-open    # print the link instead of opening the browser
```

With the server off, `recall ui` starts nothing and prints how to turn it on.

The page has one search box and these filters:

- Mode: words and meaning, exact words, or meaning only. Meaning only is greyed out, with the reason, until a meaning model is downloaded.
- When: any time, the last hour, today, yesterday, the last 7 days, or a custom from and to.
- Kind (screen, audio or both), app, and speaker. The app and speaker lists hold what Recall has seen.

Before you search, the page shows where you left off, the last 5 places you worked in the past two hours, and the web searches Recall saw in the last day. Click a window to see the screen and what was said at that moment, or a search to search your history for it. Press `/` outside a text field or list to jump to the search box.

Results come grouped by day. Each shows the time, the app or speaker, the window title and page address when there is one, and a few words with the match marked. Use the up and down arrows to move between results and Enter to open one.

An open result shows:

- The screen at that moment, from the visual record, with Previous and Next buttons and a slider over the frames five minutes either side. Next to each frame is the screen text saved nearest it. Without a visual record for that time, the page says so.
- What was said a minute either side, with speaker labels. For an audio result, its own line is highlighted.

Everything stays on this Mac. The page is plain HTML, CSS and JavaScript shipped inside Recall.app. It loads no fonts, scripts or anything else from the internet, and it only talks to the server on 127.0.0.1.

How the page gets the token: `recall ui` opens `http://127.0.0.1:3939/ui/#ticket=...`. The ticket works once, within two minutes. The page trades it for the server token, keeps the token in that browser tab only and removes the ticket from the address bar. So your browser history, which a browser may sync to its cloud, only ever holds a used ticket. Closing the tab forgets the token. A bookmark or an old link says to run `recall ui`, and so does an open page after `recall server rotate-token`.

How frames are shown: the server decrypts that 5-minute video file into a private temporary file, reads one frame, deletes the file and sends the picture. Nothing is cached, on disk or in the browser.

To try the page on made-up history, without your recordings or the Keychain:

```sh
RECALL_UI_DEMO_PORT=3940 swift test --filter serveASearchPageDemo
```

It prints a one-time link to open within two minutes, serves five moments, a short conversation and an 8-frame video for ten minutes, then deletes it all. Its keys live only in memory.

## Uninstall

```sh
scripts/uninstall.sh
```

It quits Recall, stops any `recall mcp` or `recall server` that an assistant started from the app, turns off Start at login, and removes Recall.app and the `recall` link. Then it asks whether to delete your history (the data folder) and Recall's two Keychain keys. Anything but `yes` keeps them. `--delete-data` deletes them without asking, `--keep-data` keeps them without asking, and `--dry-run` prints every step and changes nothing. Use the same `--prefix` and `--bin-dir` you installed with.

Delete the keys together with the folder. A key without its folder is useless, and a folder without its keys can never be opened again.

Three things the script leaves behind:

- The downloaded models. Delete `~/Library/Application Support/Recall/models` and `~/Library/Application Support/FluidAudio/Models` if you like. Other apps that use FluidAudio may share the second folder.
- The assistant's setting. Remove it with `claude mcp remove recall`, or delete the `recall` entry in Claude Desktop's config.
- The permission switches. To clear them, run `tccutil reset All io.github.harsha0912.recall` yourself. That also clears the switches of any other Recall build on the Mac.

## Troubleshooting

- **A permission is on but Recall acts as if it is off.** Quit Recall from its menu and open it again. Screen Recording always needs this, and macOS offers a Quit & Reopen button for it.
- **The Keychain asks for your password after every build, or the switches stop working.** Your build is signed ad hoc, and install.sh prints a big warning when it is. An ad hoc signature is a fingerprint of the exact file, so each build looks like a new app. Make a free certificate once (see "Why the signing step matters") and run `scripts/install.sh` again. You may need to turn each switch off and on one last time.
- **The welcome window does not come back.** It remembers what you skipped in `onboarding.json` in the data folder. Delete that file and reopen Recall.

## How much disk

Measured on this Mac (M5 Max, 64 GB, heavy tier, 4112 x 2658 display). "A day" is 8 active hours. `recall status` shows your own numbers: the size of each store, the total against the budget, how fast each grew over the last 3 days, and about how many days are left.

| Store | Per active hour | Per day | Kept for | Steady state with default settings |
| --- | --- | --- | --- | --- |
| Screen text and its keyword index | 3.1 MB | 25 MB | 90 days | about 2.3 GB |
| Meaning search vectors | 2.2 MB | 18 MB | 90 days | about 1.6 GB |
| Video, busy screen | 155 MB | 1.2 GB | 14 days | 17 GB |
| Video, nearly idle screen | 4 MB | 32 MB | 14 days | 0.5 GB |
| Audio, per stream, while someone speaks | 4.5 MB | 9 MB for 2 hours of speech | 30 days | 0.3 GB for one stream, 0.5 GB for both |
| Anything, while idle or silent | 0 | 0 | | |

Where the numbers come from:

- Text and vectors: `StorageBenchTests.simulatedHourOfScreenText` (run it with `RECALL_STORAGE_BENCH=/path/out.json swift test --filter simulatedHourOfScreenText`), a made-up hour of a document being edited, a page being scrolled and a chat window, captured every 2 seconds, with 384-dimension vectors like bge-small. Before shared text blocks the same hour took 12.0 MB (7.6 MB text and index, 4.4 MB vectors). Real screens vary: a page you read once costs more than a window you keep editing.
- Video: `recall visual spike`, 10 minutes each (see "Visual record" below).
- Audio: AAC at 24 kbps, about 25 KB per 20 seconds of saved audio. Only speech is saved, so the per-day number is your hours of talking, not your hours at the Mac.
- The light tier is not measured here. It keeps half the resolution and 7 days of video, so estimate a third of the video numbers until someone measures the 8 GB Air.

Recall writes nothing while there is nothing to record. With the same window on screen, screen text writes nothing to `recall.db` or its WAL (`anHourOfTheSameWindowWritesNothingAfterTheFirstCapture`), and the visual record keeps no frame and writes no file (`anHourOfAnUnchangedScreenKeepsOneFrameAndWritesNoFile`). With the mic on in a quiet room, no audio file, row or transcript is written (`tenMinutesOfAQuietRoomWriteNothingAndNeverAskTheSpeechCheck`, `silenceWritesNothingEvenWithoutTheLevelGate`), and a sound with no speech in it is checked by a small voice detector and dropped before it is written (`soundWithoutSpeechIsNeitherSavedNorTranscribed`). The only file that changes while idle is `app-status.json`, rewritten every 30 seconds so `recall status` knows the app is alive.

## Benchmarks

### Speech to text

Measured on an M5 Max with 64 GB, in 30 second chunks the way the app transcribes. Lower WER is better. "Wait" is the time from the end of a chunk to its text. The full tables, the method and every other engine are in [bench/results/RESULTS.md](bench/results/RESULTS.md) and [bench/README.md](bench/README.md).

| Engine | Meeting with crosstalk, WER | Clean speech, WER | Median wait | Peak memory |
| --- | --- | --- | --- | --- |
| FluidAudio Parakeet v2 (used by both tiers) | 17.8% | 3.6% | 0.18 s | 152 MB |
| FluidAudio Parakeet v3 | 18.5% | 3.9% | 0.20 s | 179 MB |
| whisper.cpp large-v3-turbo | 20.9% | 2.4% | 0.31 s | 2203 MB |
| WhisperKit large-v3-turbo | 21.0% | 1.8% | 1.32 s | 703 MB |

Speaker labels use FluidAudio's offline diarizer: 26.9% DER on the meeting, and it found 4 of 4 speakers.

The M2 Air has not been measured yet. Its pick is an estimate until someone runs the benchmark there (issue #17).

Measured through Recall itself on this Mac (M5 Max), 10-minute clips:

| Clip | Whole file | 30 s chunks |
| --- | --- | --- |
| Four-person meeting (AMI), word error | 16.4% | 17.8% |
| One reader (LibriSpeech), word error | 1.8% | 3.6% |
| Meeting, speakers found (4 real) | 4 | 4 |
| Meeting, time taken including model load | 5.0 s | 8.7 s |

### Visual record

Measured on Harsha's M5 Max (4112 x 2658 display) with `recall visual spike`, 10 minutes each, on 2026-11-29. Disk use depends almost entirely on how much the screen changes:

| Run | Frames kept | Disk per hour | Recorder CPU, average (peak 1 s) | Energy |
| --- | --- | --- | --- | --- |
| Heavy, real screen, busy | 442 of 603 | 155 MB | 2.1% of one core (9.0%) | 36 mW |
| Heavy, real screen, nearly idle | 2 of 611 | 4 MB | 1.6% (7.6%) | 57 mW |
| Light, real screen, busy | 293 of 304 | 49 MB | 1.4% (9.9%) | 19 mW |
| Light, real screen, light use | 21 of 307 | 5 MB | 1.1% (7.1%) | 38 mW |
| Heavy, synthetic typing and scrolling | 199 of 600 | 149 MB | 0.4% | not measured |
| Light, synthetic typing and scrolling | 149 of 300 | 69 MB | 0.1% | not measured |

These runs were measured when the heavy tier recorded at full resolution (1.0). Since December 12, 2026 both tiers record at 0.5, normal sharpness on a Retina screen, so expect heavy-tier video closer to the light-tier rows; set `resolutionScale` to 1.0 to get full resolution back. At full resolution, a busy 8-hour day is about 1.2 GB on the heavy tier (17 GB for 14 days) and 0.4 GB on the light tier (2.8 GB for 7 days). If every frame changes, as with a video playing full screen, the cap allows about 450 MB an hour on heavy and 140 MB on light. The light-tier numbers come from this Mac at half resolution; nobody has measured the 8 GB Air yet. CPU counts only the Recall process, not the work macOS itself does to capture the screen.

### CPU, memory, battery and disk

Measured on the M2 Air. CPU is a 3-minute `sample` per row on build 60dd935, as a share of one core. Disk is a 40-minute span on 2aa0653, scaled to an hour. Idle means nobody used the Mac but the room was not silent, so speech detection and transcription ran. Capturing means opening 6 web pages in Chrome. The M5 Max is not measured yet. See issue #11.

| Machine | Tier | CPU while idle | CPU while capturing | Memory | Disk per hour |
| --- | --- | --- | --- | --- | --- |
| M2 Air, 8 GB | light | 6.4% average, 43.2% peak | 4.6% average, 11.8% peak | TBD | about 15 MB with video and audio |
| M5 Max, 64 GB | heavy | TBD | TBD | TBD | TBD |

### Nightly digest model

Measured on December 12, 2026 on an M5 Max with 64 GB (Mac17,6, macOS 27.2.1), Qwen3 8B Q4_K_M through llama.cpp b13171 on Metal, through the build queue at background priority, which is how the app starts the worker too. The GPU was checked to be under 60 % busy before each run. Days are made up: the English one is `Tests/RecallDigestBench` (15 windows and 9 lines of speech); the Japanese one is 12,000 characters of made-up speech lines.

| Run | Model load | Prompt | Answer | Total | Peak memory |
| --- | --- | --- | --- | --- | --- |
| English day, worker alone | 2.7 s | 649 tokens, 0.4 s | 355 tokens, 21.8 s | 25.5 s | 6.4 GB resident, 1.5 GB footprint |
| English day, whole path to the encrypted file | 1.8 s | 649 tokens, 0.4 s | 355 tokens, 21.5 s | 23.8 s | same worker |
| Japanese day, 12,000 characters, worker alone | 2.0 s | 6,315 tokens after cutting 3,786 characters, 10.6 s | 396 tokens, 25.7 s | 38.7 s | 5.3 GB resident, 1.5 GB footprint |
| English day, first version, model file not in the disk cache | 9.9 s | 627 tokens, 0.8 s | 63 tokens, 3.1 s | 14.4 s | 6.4 GB resident |

Time to the first answer token is the model load plus the prompt: about 3 s with the model file in the disk cache, about 11 s without it, and 13 s for the long Japanese day. The last row is from before the grammar asked for at least one project, when the model left every list empty. Memory comes from `/usr/bin/time -l` on `recall-digest-worker`: "maximum resident set size" counts the 5 GB model file mapped into memory, "peak memory footprint" does not. The worker binary is 0.9 MB and `llama.framework` adds 15 MB to the app (arm64 slice).

The commands:

```sh
swift build -c release --product recall-digest-worker
swift build -c release --product RecallDigestBench
mkdir -p .build/digest-run && cd .build/digest-run
# download the pinned file into models/Qwen/Qwen3-8B-GGUF/<revision>/ and check its SHA-256
../release/RecallDigestBench --out bench --print-request > request.jsonl
/usr/bin/time -l ../release/recall-digest-worker --model models/.../Qwen3-8B-Q4_K_M.gguf < request.jsonl
../release/RecallDigestBench --out bench --models models --worker ../release/recall-digest-worker
```

### Compared with Screenpipe

Recall's CPU and disk numbers are from the M2 Air above. Screenpipe's come from [its README](https://github.com/screenpipe/screenpipe), read on December 13, 2026; they are its own estimates, not our measurements.

| | Recall | Screenpipe |
| --- | --- | --- |
| Answer "what have I been working on?" | 1 MCP call and 579 tokens on a scripted test day (build 60dd935) | Search tools over the raw capture history |
| Screen text, search index and vectors per 8-hour workday | At least 3.6 MB, scaled from a 40-minute run on 2aa0653 (vectors were undercounted while the index waited for battery) | Not published |
| CPU | 6.4% of one core idle (room not silent), 4.6% capturing | About 5 to 20% while capturing |
| Telemetry | None. Your history never leaves the Mac | PostHog and Sentry on by default, can be turned off |
| Encryption at rest | Always: SQLCipher database and encrypted media files, keys in the Keychain | Optional |
| Password prompts and password managers | Never recorded: the macOS password prompt and 23 password-manager and 2FA bundle IDs (about 15 apps) are left out of text and video | Password filters and a PII model |
| Platforms | macOS only | macOS, Windows and Linux |
| License | MIT, free | Source-available commercial license, free and paid plans |

## Sleep, lock and login

Recall stops before your Mac sleeps and starts again when it wakes. macOS waits for it: the video segment and audio clip in progress are encoded, encrypted and saved before the Mac sleeps, or after 20 seconds if something hangs. A recorder that takes more than 10 seconds to stop is left behind and named in `recall status` under "Still stopping"; the rest still start at wake.

While the screen is locked, the screensaver runs or another user has the screen, Recall records nothing: no screen text, no video, no audio. The meaning index stops too and gives back the memory its model used. A lock always wins over wake. If the Mac wakes to a locked screen, Recall waits for the unlock. If the Mac wakes without turning the display on, as Power Nap does, Recall records nothing until the display comes on.

When only the display sleeps and the screen is not locked, Recall stops screen text and video but keeps the microphone going, and system audio too if call mode is on. A call you take with the display off is still recorded. Lock the screen if you want everything to stop. While the screen is locked the audio recorder drops every sample it receives, so even a microphone that is slow to let go records nothing.

Every 5 seconds Recall also checks the session. A lock it finds there stops everything at once, even without a notice. Only an unlock notice, or a check that clearly reads unlocked, starts recording again. On current macOS the lock flag simply disappears when the screen is unlocked, so Recall learns what that means on your Mac first: once it has seen the flag set while macOS said the screen locked, a missing flag counts as unlocked and a missed unlock notice is caught within about 10 seconds. Until then, after a macOS update, or if a lock ever arrives without the flag, only the unlock notice counts, and a missed one leaves Recall stopped until the next unlock. `recall status` shows which it is as "Lock check: confirmed on this macOS build" or "Lock check: notices only". Waking from sleep without a lock starts recording at once.

Locking the screen or switching to another user turns call mode off, including a lock Recall found by checking rather than by a notice. Turn it on again after you come back. A pause you chose stays a pause through sleep and lock. A timed pause ends at the time you picked, even if the Mac was asleep then.

At login, Recall waits for the Keychain if it is not unlocked yet. It tries 8 times over about 2.5 minutes. Only the first try may show a Keychain dialog; the retries ask the Keychain not to. If you choose Deny, Recall does not ask again. If the screen or the microphone is not ready, those recorders retry on their own, and so does the local server if its port is taken.

`recall status` shows what happened last:

```
  Last transition: wake (system): handled at 08:14:03
  Subsystems: capture away (screen locked); video away (screen locked); audio away (screen locked); indexer away (screen locked)
  Away: screen locked
  Lock check: confirmed on this macOS build (25A100)
  Note: every source stopped and saved before sleep
  Start at login: enabled, app at /Applications/Recall.app
```

Each transition also writes one line to the unified log, subsystem `io.github.harsha0912.recall`, category `capture`:

```sh
log show --last 1h --predicate 'subsystem == "io.github.harsha0912.recall"'
```

`recall login-item status` says whether Start at login is on, which copy of Recall.app it is, and warns when the running app is a different copy. Running `enable` twice registers once.

Not proven yet: none of this has run through a real sleep, lid close, lock or login. The tests drive every transition and order with fakes, and `scripts/verify-sleep-cycle.sh` drives simulated ones against a real app. What a real cycle must still check is listed in DECISIONS.md.

## Known limits

- Apple Silicon only. Intel Macs are not supported.
- On the search page, screen text that itself contains `**` is highlighted in the wrong place, because the server marks matches with `**`.
- Every frame on the search page decrypts its whole 5-minute file, so the slider fetches a frame only once you stop dragging.
- The search page uses the browser's clock and time zone.
- Meaning search needs macOS 15 or newer. On macOS 14 search is keyword only.
- macOS itself asks every so often whether Recall may continue to record the screen and audio. That reminder comes from macOS, and Recall cannot prevent it.
- Private window detection reads window titles only, both the window list's and the one Accessibility reports. It catches "Private Browsing", "Incognito", "InPrivate" and the translated markers in `ExclusionDefaults.swift`. Only Chrome Incognito was checked on a real Mac. Safari's own strings suggest it adds "Private Browsing" to the title, but nobody has opened a Safari, Edge, Brave or Firefox private window to check. A private window without one of those markers in either title is recorded. If you use one, add that browser's bundle ID to `excludedBundleIDs` in `config.json`.
- The video has no frames from the last 2 to 5 seconds before recording stops, pauses or the screen locks, because no check has passed them.
- Frames wait in memory until a check passes them. At the heavy tier's reduced scale that is about 45 MB. The hold never takes more than 256 MB; past that the oldest frames are dropped.
- If macOS refuses to apply a new video filter, Recall records no video until it does, retries after 0.5, 1, 2, 4 and 8 seconds and then every 15 seconds, and the status says "the screen filter could not be updated, retrying".
- Recall treats an app as a browser when its bundle ID is on its list, or its bundle holds a Chromium framework (a framework with `chrome_100_percent.pak`) or Gecko (`XUL`), or it registers to open http or https addresses. Electron and CEF apps (an `app.asar`, `Resources/app`, `Electron Framework` or `Chromium Embedded Framework` in the bundle) are not browsers, even when they register for http. A browser built on Electron, or a WebKit browser that is neither listed nor registered for http, is missed. Its windows are still left out of the video when their Accessibility title has a private marker. An app that registers for http without being a browser, such as a browser picker, has its windows left out of the video.
- A Gecko app that is not a browser, such as Zotero or Betterbird, counts as a browser, so its text and video are left out unless Recall can read a page address. There is no setting to change that yet, and the status does not say so.
- Browsers built on Electron, such as Min, Ferdium or Rambox, are never checked against the blocked sites ([#95](https://github.com/Harsha0912/recall/issues/95)). Their windows are still left out of the video while their title is unread or has a private marker.
- A window of any app other than a browser stays out of the video until Recall has read its Accessibility title once, and after that until its window-list title changes. Frames are dropped for a moment when such a window opens or changes its title. An app that does not list its windows to Accessibility is left out of the video altogether, and the status names it, for example "a Notes window that could not be read". Without Accessibility permission this check is off and the window-list title alone decides.
- The video status says "no frames from macOS for N s" when a display is awake and the stream has sent nothing for 20 seconds. A screen that does not change can send few frames, so this is not always a fault, and Recall does not restart the stream for it.
- The Dock draws the thumbnail of a minimized window, and the Dock is recorded, so a minimized private window's thumbnail can reach the video.
- A browser window that opens, is captured and closes again within a few milliseconds, before the window list is read for that frame, can reach the video. Safari's picture in picture is drawn by a system process, not by Safari, so it is kept unless its title has a private marker.
- When a browser is in front and Recall cannot read the page address, it skips the page instead of saving it, because it cannot check the blocked sites. New tabs, settings pages and some browsers we have not tested are skipped this way.
- A browser window that is not in front is read again when its title or frame changes, and otherwise in turn with the other windows, two a refresh, one refresh every 2 seconds. With six browser windows on screen each is read about every 6 seconds. If its page turns into a blocked site without changing the window title, the video keeps it until that turn comes. The window in front is still checked on every frame.
- Browser windows on another Space are left out of the video until you switch to them and the next refresh checks them. Frames are dropped for a moment whenever a browser window's title changes.
- In call mode, system audio records silence while any browser window is private, shows a blocked site or was not read as an allowed site, or an excluded app runs with no window. A browser's own pages count as read and allowed for sound: a new tab, settings, history, DevTools, or any `chrome:`, `about:`, `edge:`, `brave:`, `vivaldi:`, `opera:`, `arc:` or `devtools:` address in the address bar, unless the window is private. They are still left out of the video and the text, and Recall still stores no address for them. A window with no address bar counts as read too when every page in it has one of those addresses, such as DevTools in its own window or the profile picker. The status line then says "silenced" and why: Accessibility is not granted, a private window or a blocked site in a named browser, or a browser window that could not be read. When more than one applies it names each, private windows first, for example "silenced: a private window in Google Chrome and a blocked site in Google Chrome". It never shows the window title or the address. If the check itself fails or takes more than 5 seconds, the status says "the privacy check failed" or "did not finish", and the audio is dropped. macOS gives sound per app, not per window, so when one browser has an allowed and a blocked window, all of that browser's sound is dropped, and with it every other app's sound, because a browser plays through helper processes macOS cannot leave out one by one.
- A browser window on another Space is read only if Accessibility lists it, and macOS may not list it. While one is not read, system audio is silenced. The same goes for a browser window Recall cannot match to what Accessibility reports. Untitled helper windows such as tooltips and menus do not count, but an unread picture-in-picture video or a popup with a title does. When a window could not be read, `recall status` adds a line under the audio line for each browser, for example `Google Chrome: 1 window in doubt (not on screen, minimized unknown, layer 0, normal size, Accessibility did not list it)`. The facts are fixed words about the window, never its title or address: on screen or not, minimized or not, its window layer, small or normal size, whether Accessibility listed it, whether the address field was found and its value read, whether the walk hit its node or time limit, whether the survey ran out of time before reaching it, and whether another window has the same frame. Each survey whose result differs from the one before also writes one line with the same facts to the unified log, subsystem `io.github.harsha0912.recall`, category `audio`.
- With `"recordPrivateWindows": true` the two limits above change: a private window no longer silences system audio, and neither does a browser window that is not on screen. In exchange, a blocked site that plays sound in a window Recall cannot read, such as one on another Space, is recorded while call mode is on. Blocked sites in windows Recall can read, and excluded apps, are still left out.
- The rule above is narrower for Chromium browsers. One in doubt (Chrome, Edge, Brave, Arc, Vivaldi, Opera) silences system audio only while that browser plays sound, as Core Audio reports it, from the last check that saw it quiet until the next check has seen it quiet again. The status then reads, for example, "Google Chrome has a window that could not be read; system audio is silenced while Google Chrome plays". Until Recall has seen that browser's own sound process (one whose parent chain leads to the browser), everything stays silenced. A call in that same browser is still silenced while it has unread windows, until each of those windows has been seen once on the current Space; after that Recall remembers its address while its title stays the same and the window is not on screen. Safari and Firefox always silence everything while in doubt, because their sound cannot be tied to the browser. An excluded app with no window silences everything, unless Recall sees a sound process that is the app itself or one of its child processes; then it silences only while that app plays. Sound the app plays through a shared system service is not tied to it, and is kept while the app's own process is quiet. When any app starts or stops using sound while a browser is in doubt, Recall drops the audio held since the last check and silences until the next one.
- A blocked site playing in a background tab is heard when the tab in front is allowed. Recall reads the address of the tab in front of each window only, and macOS gives sound per app, not per tab.
- System audio is saved only around speech, like the microphone. In call mode, music, a game or a video with no talking is not saved at all, and a song under a call is kept only while someone talks over it. `recall audio record --keep-silence` keeps everything. The audio line in `recall status` counts what the speech check threw away ("N without speech not saved").
- Quiet speech can be missed. A 30 ms frame counts as speech when it is louder than -55 dBFS and at least 10 dB above the room's noise floor, which the detector follows as it changes. A chunk needs 0.15 s of such frames to be kept, and then Silero VAD must give at least 0.5 to one 256 ms window in it. A whisper, a speaker across the room or a call turned down low can fall under that and is not saved. Nobody has measured where that line falls on a real microphone yet.
- System audio is kept only after a privacy check that ran after it was heard, so it reaches transcripts 2 to 4 seconds late, and the last 2 to 4 seconds before call mode turns off, the screen locks or Recall quits are lost. An excluded app that starts and stops playing between two checks, 2 seconds apart, can still be kept. A new browser window is noticed the moment it opens, and the audio from then until the next check is dropped, but a page in an existing window that visits a blocked site and leaves it again between two checks is not.
- Pausing throws away audio still waiting for transcription. Locking the screen, sleep and quitting save it instead.
- Sleep, wake, lock, unlock, lid close, fast user switching and login have not been through a real cycle. Only simulated transitions and unit tests prove them so far.
- If macOS ignores Recall's request to wait at sleep, or the stop takes longer than 20 seconds, the video segment in progress can be lost. It lives in memory until it is saved.
- The speech model stays in memory while the screen is locked. Only the meaning index model is released.
- If the local server's listener fails on its own while the Mac is awake, nothing reopens it until the next wake or restart.
- The redactor works on text. It catches common secrets (cards, API keys, private keys, passwords, tokens in URLs) but not every format, and it masks a little too much sometimes, such as a word after "password is".
- A secret visible on screen in an app that is not excluded ends up in the video. Text redaction cannot scrub pixels. Blurring text that Vision reads and the redactor flags cost 77 ms per frame in fast mode and 324 ms in accurate mode, which we did not adopt (DECISIONS.md). Add the app to `excludedBundleIDs`, or pause first.
- When a window's text keeps growing, for example a chat reply being written, Recall updates the last moment instead of saving a copy every 2 seconds. Only the latest version of that moment is kept.
- No OCR yet. Apps that do not expose their text to Accessibility are saved with only their window title. The visual record still has their pixels.
- The 5-minute video file in progress lives in memory, never on disk, so a crash loses up to 5 minutes of video.
- A display plugged in after recording started is recorded only after the next pause and resume, or a restart.
- `recall delete` cannot be sure the app dropped what it holds in memory if the app does not answer within 3 seconds. "Delete recent history" says what to do then.
- Speaker names can change for up to 10 minutes after the words were said, when the slower offline pass labels the stretch again (heavy tier only), and they start over when the app restarts. "Speaker 2" today and "Speaker 2" tomorrow are not the same person.
- The light tier has not been measured on the 8 GB M2 Air it is meant for. Every number here comes from an M5 Max. There, the offline speaker relabel pass peaked near 1.1 GB of memory, which is why the light tier turns it off.
- The microphone inside the app is unverified. On the integration run the app reported the mic as recording once the permission showed as granted, but nobody checked a clip or its transcript. The same code path is tested with a recorded WAV file in place of the microphone.
- Delete removes the words from the database files, not from your disk's history. After a delete, Recall zeroes the deleted rows and freed pages (`PRAGMA secure_delete`), rebuilds both search indexes so the words leave them, and empties the WAL file. A test decrypts every page of `recall.db` and `recall.db-wal` and finds nothing. What Recall cannot reach: older copies of those pages that the SSD keeps until it reuses the blocks, APFS snapshots, and Time Machine backups of the data folder. Those copies are still encrypted, so reading them needs the database key from your Keychain. To keep deleted minutes out of backups, exclude the data folder from Time Machine.
- When a delete cannot finish scrubbing, for example because another program is reading the database, `recall delete` says the text is gone from search and the scrub will finish later, instead of "Deleted".
- Screen text that repeats is stored once, but the keyword index still holds every moment in full, so it is now the biggest part of the text store. Indexing the shared pieces instead would change which moments a search finds.
- The voice detector that drops audio without speech (Silero VAD, through FluidAudio) has only run in tests with a stand-in. Its threshold is low on purpose, so it keeps more than it drops. If its model cannot load, every chunk with sound is kept.
- A database made before delete started scrubbing freed pages still holds text deleted back then in its free pages, until a one-time `VACUUM` rewrites the file ([#72](https://github.com/Harsha0912/recall/issues/72)).
- If another program has the database open for reading at the moment of a delete (for example `recall mcp`), the WAL cannot be emptied straight away. The old page copies stay in it until the next checkpoint, which SQLite runs on its own as writes continue.
- A delete rebuilds the whole search index, which took 1.2 s on a test database of 100,000 moments (221 MB). Recording waits for it. The time grows with the size of your history.
- A plain text digest copy (`digest.plainTextFolder`) is outside Recall's encryption. Any program running as you can read it, and so can backups and sync tools that reach that folder. Recall only replaces or deletes the original, unchanged export in the configured folder. Even unchanged copies may remain if metadata was lost, the file moved or the setting changed. Check those locations separately.
- The nightly digest usually runs on the morning wake, not in the night, when the Mac sleeps at night.

## Contributing

See CONTRIBUTING.md. Before you pick up work, read docs/ROADMAP.md, which covers the goal, the milestones and the two rules every change is checked against.

## License

MIT. See LICENSE.
