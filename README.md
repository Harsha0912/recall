# Recall

Recall records what is on your Mac's screen, and later what you hear, so you can search it. It is free and open source, runs on Apple Silicon, and keeps everything on your Mac. There are no accounts, no cloud, no telemetry and nothing to pay for.

It is a self-hosted alternative to [Screenpipe](https://github.com/screenpipe/screenpipe). We wrote it from scratch in Swift. DECISIONS.md explains why.

## Status

Early. Milestone 1 works end to end on screen text: a menu bar app reads the front window through Accessibility, skips excluded apps and private windows, masks secrets, saves to an encrypted database, and `recall search` finds it again. The menu is bare and there is no search window yet.

Milestone 2 adds audio, transcription and a local API.

## Build from source

You need macOS 14 or newer on Apple Silicon and Xcode 16 or newer.

```sh
git clone https://github.com/Harsha0912/recall.git
cd recall
scripts/build-app.sh
```

That builds `build/Recall.app` with the `recall` command inside it, and code signs both.

### Why the signing step matters

macOS remembers two things about Recall: the Accessibility switch, and which programs may read the database key in your Keychain. It recognises Recall by its code signature, not by where the file sits. The script signs with your "Apple Development" certificate, and that signature stays the same every time you rebuild, so both grants keep working.

If you have no such certificate, the script signs "ad hoc" and prints a warning. Then every rebuild looks like a brand new app: the Keychain asks for your password and the Accessibility switch has to be turned off and on again. To get a free certificate, open Xcode, go to Settings, Accounts, sign in with your Apple ID, then Manage Certificates, +, Apple Development. To pick a different certificate, set `RECALL_SIGN_IDENTITY` to its name or hash before running the script.

## Start recording

1. Run `open build/Recall.app`. A clock icon appears in the menu bar.
2. The first time, macOS asks for the Accessibility permission. Open System Settings, Privacy & Security, Accessibility, and turn on Recall. If Recall is not in the list, click +, pick `build/Recall.app`, and turn it on.
3. Click the menu bar icon. It should say "Recording" and count the moments saved.

The app checks the screen every 2 seconds and only saves when something changed.

## Search

Put the CLI on your PATH once:

```sh
mkdir -p ~/.local/bin
ln -sf "$PWD/build/Recall.app/Contents/MacOS/recall" ~/.local/bin/recall
echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zshrc   # then open a new terminal
```

```sh
recall search budget                      # every word must match
recall search 'meet*' --app Safari        # * matches the start of a word; quote it in zsh
recall search invoice --since 2h --limit 5
recall search invoice --since yesterday --json
recall search github.com                  # punctuation inside a word is fine
recall status                             # data folder, moment count, what the app is doing
recall permissions                        # how to grant each permission
```

`--since` takes `30m`, `2h`, `3d`, `today`, `yesterday` or a date like `2026-11-28`. An impossible date such as `2026-02-31` is an error.

Before anything is recorded, `recall search` prints "No recordings yet." and creates nothing.

`recall status` shows two different permissions. "Recall app" is what the menu bar app last reported in `app-status.json`, including whether it has Accessibility. "This terminal" is the permission of the terminal you typed the command in, which is what `recall capture` uses.

You can also capture from a terminal with `recall capture --once` or `recall capture --interval 5`. In a terminal, macOS checks the terminal app's Accessibility permission, not Recall's, so add your terminal to the same list if you want this.

Use the `recall` inside `build/Recall.app`, not `swift run recall`. The `swift run` copy is not signed like the app, so the Keychain asks for your password before it can open the database.

## Skip your own apps and sites

Recall already skips password managers and a short list of banks and health sites. To add your own, create `config.json` in the data folder. `recall config path` prints where it goes.

```json
{
  "excludedBundleIDs": ["com.example.MyBankApp"],
  "excludedHosts": ["mycreditunion.org", "myclinic.example"],
  "captureIntervalSeconds": 2
}
```

Every key is optional. Apps and sites are added to the defaults, never instead of them. A site also covers its subdomains. To find an app's bundle ID, run `osascript -e 'id of app "App Name"'`. Quit and reopen Recall after editing.

Run `recall config show` to see the full list in effect. If the file has a typo or an unknown key, Recall stops with an error naming the file instead of ignoring it.

## Pause recording

Run `recall pause`. The app stops capturing within about two seconds, and `recall resume` starts it again. Quitting Recall from its menu also stops everything. See "Milestone 2: Shared contracts" below for the other switches.

## Where your data lives

Everything is in `~/Recall/recall.db`, a SQLCipher database. Every page of the file is encrypted with a random 256-bit key. The key is in your login Keychain as "Recall database key" (service `io.github.harsha0912.recall`, account `database-key`). Nothing is sent anywhere. The folder is readable by you only, and so are the database files.

One catch about backups: the login keychain is an ordinary file, and Time Machine backs it up, encrypted with your login password. So a Time Machine backup holds both `recall.db` and its key, and someone with the backup and your login password could read your history.

If the database exists but the key is gone, Recall stops with an error instead of making a new key, because a new key can never open the old file.

Before saving, Recall skips password managers, private browser windows and a short list of banking and health sites, and it masks card numbers, API keys, private keys and passwords as `[REDACTED:card]` and so on. ARCHITECTURE.md shows the order these steps run in.

To use a different folder, set `RECALL_DATA_DIR` or pass `--data-dir` to the CLI.

## Uninstall

1. Quit Recall from its menu.
2. Delete `build/Recall.app`, or wherever you moved it, and the `recall` link if you made one.
3. Delete your history: `rm -rf ~/Recall`.
4. Delete the key: open Keychain Access, search for "Recall database key", and delete it. Or run `security delete-generic-password -s io.github.harsha0912.recall -a database-key`. Without the key, an old database can never be opened again, so delete both together.
5. In System Settings, Privacy & Security, Accessibility, select Recall and click the minus button.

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

### CPU, memory, battery and disk

Not measured yet. See issue #11.

| Machine | Tier | CPU while idle | CPU while capturing | Memory | Disk per hour |
| --- | --- | --- | --- | --- | --- |
| M2 Air, 8 GB | light | TBD | TBD | TBD | TBD |
| M5 Max, 64 GB | heavy | TBD | TBD | TBD | TBD |

## Known limits

- Apple Silicon only. Intel Macs are not supported.
- Private window detection reads the window title only. It catches "Private Browsing", "Incognito" and "InPrivate". Safari's own strings suggest it adds "Private Browsing" to the title, but nobody has opened a Safari or Brave private window to check. A private window without those words in its title is recorded. If you use one, add that browser's bundle ID to `excludedBundleIDs` in `config.json`.
- When a browser is in front and Recall cannot read the page address, it skips the page instead of saving it, because it cannot check the blocked sites. New tabs, settings pages and some browsers we have not tested are skipped this way.
- The redactor works on text. It catches common secrets (cards, API keys, private keys, passwords, tokens in URLs) but not every format, and it masks a little too much sometimes, such as a word after "password is".
- When a window's text keeps growing, for example a chat reply being written, Recall updates the last moment instead of saving a copy every 2 seconds. Only the latest version of that moment is kept.
- No OCR yet. Apps that do not expose their text to Accessibility are saved with only their window title.
- No Pause item in the menu and no search window yet. Use `recall pause` and `recall resume`.
- No visual record yet. Milestone 2 plans to keep the screen's pixels next to the text (issue #22). When it lands, a secret that shows on screen in an app that is not excluded will be in the video, because text redaction cannot scrub pixels.

## Milestone 2

Each milestone 2 area has its own section below. Edit only your own section, so branches merge without conflicts.

### Milestone 2: Shared contracts

The switches every recorder follows live in `control.json` in the data folder. Change them from a terminal:

```sh
recall pause                 # stop all recording
recall resume                # start again
recall call-mode on          # also record system audio, the other side of a call
recall call-mode off         # microphone only (the default)
recall delete --last 15m     # says what it would delete
recall delete --last 15m --yes   # deletes screen text, transcripts, audio and video
```

`--last` takes `5m`, `15m`, `60m`, or any number of minutes (`m`) or hours (`h`) up to a week. A recording that only partly falls in the range is deleted whole. `recall status` shows the switches, all three permissions of the app, and one line per recorder.

Audio and the visual record need two more permissions. Click the Recall icon and pick "Request permissions…". Recall asks for each missing permission and opens the right page of System Settings. Screen Recording takes effect after macOS quits and reopens Recall. `recall permissions` lists the steps.

`config.json` also takes these keys. Every one is optional:

```json
{
  "transcriptionTier": "auto",
  "visualRecord": {"enabled": true, "resolutionScale": 0.5, "maxFramesPerSecond": 0.5, "retentionDays": 7},
  "audio": {"retentionDays": 30}
}
```

`transcriptionTier` is `auto`, `light` or `heavy`, and it picks the defaults for everything else:

| Setting | light (under 16 GB) | heavy |
| --- | --- | --- |
| Visual record resolution | 0.5 | 1.0 |
| Visual record frames per second, at most | 0.5 | 1 |
| Video kept for | 7 days | 14 days |
| Audio kept for | 30 days | 30 days |
| Screen text and transcripts kept for | forever | forever |

Audio and video files go in `media/` in the data folder, encrypted with a second key from the Keychain ("Recall media key", account `media-key`). To uninstall completely, also run `security delete-generic-password -s io.github.harsha0912.recall -a media-key`.

### Milestone 2: Audio capture

Placeholder.

### Milestone 2: Transcription and speaker labels

Placeholder.

### Milestone 2: Visual record

Recall keeps the screen's pixels next to the text, so you can see exactly what a past moment looked like. Text is still what search reads. The video is a record you look up by time.

It needs the Screen Recording permission for Recall (System Settings, Privacy & Security, Screen & System Audio Recording). Without it, `recall status` shows "Visual record: needs Screen Recording permission" and screen text keeps working.

To see the screen at the time of a search hit, copy the hit's time into `recall frame`:

```sh
recall search invoice               # 2026-11-28 14:03:05  Safari | ...
recall frame --at "2026-11-28 14:03:05" --out frame.png
recall frame --at 10m --out frame.png       # ten minutes ago
recall frame --moment 4211 --out frame.png  # the first frame linked to a moment id
```

The PNG is written readable by you only. To turn the visual record off and keep only text, set `"visualRecord": {"enabled": false}` in `config.json`.

What it records:

- One video per display, in files of 5 minutes, encoded with the Mac's hardware HEVC encoder and encrypted with the media key before they touch the disk.
- A frame only when the picture changed (at least 0.1% of the screen), at most 1 frame a second on the heavy tier and 1 every 2 seconds on the light tier. A blinking cursor or the menu bar clock does not count.
- Never the pointer, never Recall's own menus, never an app on the exclusion list, and never a window whose title marks it as private. These are left out of the capture itself, not blurred later. `recall visual check-exclusion` shows a magenta square for a second and checks that the filter removes it.
- No frames while a private window, a blocked site, or a browser page whose address Recall cannot read is in front.

Pause throws away the 5-minute file in progress. Quitting, or switching to text only, saves it. Video older than the retention period (14 days heavy, 7 days light) is deleted by the retention job.

Measured on Harsha's M5 Max (4112 x 2658 display) with `recall visual spike`, 10 minutes each, on 2026-11-29. Disk use depends almost entirely on how much the screen changes:

| Run | Frames kept | Disk per hour | Recorder CPU, average (peak 1 s) | Energy |
| --- | --- | --- | --- | --- |
| Heavy, real screen, busy | 442 of 603 | 155 MB | 2.1% of one core (9.0%) | 36 mW |
| Heavy, real screen, nearly idle | 2 of 611 | 4 MB | 1.6% (7.6%) | 57 mW |
| Light, real screen, busy | 293 of 304 | 49 MB | 1.4% (9.9%) | 19 mW |
| Light, real screen, light use | 21 of 307 | 5 MB | 1.1% (7.1%) | 38 mW |
| Heavy, synthetic typing and scrolling | 199 of 600 | 149 MB | 0.4% | not measured |
| Light, synthetic typing and scrolling | 149 of 300 | 69 MB | 0.1% | not measured |

So a busy 8-hour day is about 1.2 GB on the heavy tier (17 GB for 14 days) and 0.4 GB on the light tier (2.8 GB for 7 days). If every frame changes, as with a video playing full screen, the cap allows about 450 MB an hour on heavy and 140 MB on light. The light-tier numbers come from this Mac at half resolution; nobody has measured the 8 GB Air yet. CPU counts only the Recall process, not the work macOS itself does to capture the screen.

Known limits:

- A secret visible on screen in an app that is not excluded ends up in the video. Text redaction cannot scrub pixels. Blurring text that Vision reads and the redactor flags cost 77 ms per frame in fast mode and 324 ms in accurate mode, which we did not adopt (DECISIONS.md).
- A blocked site in a browser window that is visible but not in front is recorded, because Recall only reads the address of the front window.
- A private window opened in the background can appear for up to 2 seconds, until the filter catches up. A private window in front is never recorded.
- The 5-minute file in progress lives in memory, never on disk, so a crash loses up to 5 minutes of video.
- `recall delete --last` deletes saved video, but not the file still in progress. Pause first (`recall pause`), then delete, then resume.
- A display plugged in after recording started is recorded only after the next pause and resume, or a restart.

### Milestone 2: Meaning search

Placeholder.

### Milestone 2: Menu bar controls

Placeholder.

### Milestone 2: Server and MCP

Placeholder.

### Milestone 2: Install and start at login

Placeholder.

## Contributing

See CONTRIBUTING.md.

## License

MIT. See LICENSE.
