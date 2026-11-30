# Recall

Recall records what is on your Mac's screen, and later what you hear, so you can search it. It is free and open source, runs on Apple Silicon, and keeps everything on your Mac. There are no accounts, no cloud, no telemetry and nothing to pay for.

It is a self-hosted alternative to [Screenpipe](https://github.com/screenpipe/screenpipe). We wrote it from scratch in Swift. DECISIONS.md explains why.

## Status

Early. Milestone 1 records screen text: a menu bar app reads the front window through Accessibility, skips excluded apps and private windows, masks secrets, saves to an encrypted database, and `recall search` finds it again.

Milestone 2 adds the rest: a visual record of the screen, microphone and call audio turned into text with speaker names, search by meaning, menu bar controls, a local REST and MCP server, and install scripts. Each area has its own section under "Milestone 2" below. Search runs in a terminal, through the server, or on the search page in your browser (`recall ui`).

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

Click the menu bar icon and pick "Pause recording", or press Control-Option-Command-R in any app, or run `recall pause`. Screen text, audio and the visual record all stop within about a second. "Resume recording", the same shortcut or `recall resume` starts them again. The menu also has "Pause for 15 minutes" and "Pause for 1 hour". Quitting Recall from its menu stops everything too.

## Where your data lives

Everything is in `~/Recall`, readable by you only:

- `recall.db` is a SQLCipher database with the screen text, transcripts, the meaning search vectors, and the list of audio and video files. Every page of the file is encrypted with a random 256-bit key. The key is in your login Keychain as "Recall database key" (service `io.github.harsha0912.recall`, account `database-key`).
- `media/audio` and `media/video` hold the recordings, encrypted with a second key ("Recall media key", account `media-key`).
- `config.json` is your settings, `control.json` the pause and call mode switches, `app-status.json` what the app last reported, and `server-token` the local server's token.

Nothing is sent anywhere. The only downloads are the speech and meaning search models from Hugging Face, the first time they are needed.

One catch about backups: the login keychain is an ordinary file, and Time Machine backs it up, encrypted with your login password. So a Time Machine backup holds both `recall.db` and its key, and someone with the backup and your login password could read your history.

If the database exists but the key is gone, Recall stops with an error instead of making a new key, because a new key can never open the old file.

Before saving, Recall skips password managers, private browser windows and a short list of banking and health sites, and it masks card numbers, API keys, private keys and passwords as `[REDACTED:card]` and so on. ARCHITECTURE.md shows the order these steps run in.

To use a different folder, set `RECALL_DATA_DIR` or pass `--data-dir` to the CLI.

## Uninstall

Run `scripts/uninstall.sh`. "Milestone 2: Install and start at login" below explains its options. To do it by hand:

1. Quit Recall from its menu.
2. Run `recall login-item disable` if you turned on Start at login.
3. Delete Recall.app and the `recall` link.
4. Delete your history: `rm -rf ~/Recall`.
5. Delete both keys: `security delete-generic-password -s io.github.harsha0912.recall -a database-key` and the same with `-a media-key`. Without the keys, old files can never be opened again, so delete them together with the folder.
6. Delete the downloaded models if you like: `~/Library/Application Support/Recall/models` and `~/Library/Application Support/FluidAudio/Models`.
7. In System Settings, Privacy & Security, remove Recall from Accessibility, Screen & System Audio Recording and Microphone, or run `tccutil reset All io.github.harsha0912.recall`.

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
- No OCR yet. Apps that do not expose their text to Accessibility are saved with only their window title. The visual record still has their pixels.
- A secret visible on screen in an app that is not excluded ends up in the video. Text redaction cannot scrub pixels. Add the app to `excludedBundleIDs`, or pause first.
- Speaker names can change for up to 10 minutes after the words were said, when the slower offline pass labels the stretch again (heavy tier only), and they start over when the app restarts. "Speaker 2" today and "Speaker 2" tomorrow are not the same person.
- Meaning search needs macOS 15 or newer. On macOS 14 search is keyword only.
- The light tier has not been measured on the 8 GB M2 Air it is meant for. Every number here comes from an M5 Max. There, the offline speaker relabel pass peaked near 1.1 GB of memory, which is why the light tier turns it off.
- Safari and Brave private windows are unverified, see the private window line above.
- The microphone inside the app is unverified. On the integration run the app reported the mic as recording once the permission showed as granted, but nobody checked a clip or its transcript. The same code path is tested with a recorded WAV file in place of the microphone.
- The search page has no menu item yet. Open it with `recall ui`.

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
recall delete --last 15m --yes   # deletes screen text, transcripts, audio, video and vectors
```

`--last` takes `5m`, `15m`, `60m`, or any number of minutes (`m`) or hours (`h`) up to a week. A recording that only partly falls in the range is deleted whole. If Recall.app is running, `recall delete` first asks it to drop the audio and video it still holds in memory and waits up to 3 seconds for an answer, so the deleted minutes cannot be saved a moment later. `recall status` shows the switches, all three permissions of the app, and one line per recorder.

Audio and the visual record need two more permissions. Click the Recall icon and pick "Request permissions…". Recall asks for each missing permission and opens the right page of System Settings. Screen Recording takes effect after macOS quits and reopens Recall. `recall permissions` lists the steps.

`config.json` also takes these keys. Every one is optional:

```json
{
  "transcriptionTier": "auto",
  "visualRecord": {"enabled": true, "resolutionScale": 0.5, "maxFramesPerSecond": 0.5, "retentionDays": 7},
  "audio": {"retentionDays": 30, "multilingual": false}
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

Recall records the microphone whenever it is not paused. It records system audio, what your Mac plays, only while call mode is on (`recall call-mode on`), because that is the other side of a call. The two streams are saved separately and never mixed.

Audio is cut into chunks of about 30 seconds. Each chunk is saved as an encrypted AAC file (24 kbps, mono, 16 kHz) in `media/audio/` with one row in the database, then handed to transcription. A chunk that is plainly silent is not saved. Nothing inside a chunk is ever cut out. `recall pause` stops both streams and throws away the chunk in progress.

Two permissions apply. The microphone needs Microphone. System audio needs Screen & System Audio Recording, the same switch the visual record uses. Without one, `recall status` says, for example, `Audio: mic needs Microphone permission`, and Recall looks again every 30 seconds without showing a dialog.

To check audio from a terminal, record a few seconds and listen to a clip:

```sh
recall audio record --seconds 10 --stream mic        # mic, system or both
recall audio export 3 --out clip.m4a                 # the id comes from the record output
```

`record` prints one line per saved clip. It keeps only chunks with sound in them; add `--keep-silence` to test a microphone in a quiet room. The exported file is not encrypted, so delete it when you are done. Both commands take `--data-dir`, and `--keychain-service <name>` keeps the keys of a throwaway test apart from your real ones. Run them from the signed build (`build/Recall.app/Contents/MacOS/recall`) or from a terminal that has the Microphone permission.

### Milestone 2: Transcription and speaker labels

Recall turns recorded audio into text on the Mac with NVIDIA's Parakeet TDT 0.6B v2 (English), run by [FluidAudio](https://github.com/FluidInference/FluidAudio) on the Neural Engine, and labels who spoke with FluidAudio's speaker models. Both tiers use the same model. The models download once from Hugging Face on first use (no account), about 490 MB, into `~/Library/Application Support/FluidAudio/Models`.

```sh
recall transcribe meeting.m4a                     # who said what, with times from the start of the file
recall transcribe meeting.m4a --json              # the same as JSON
recall transcribe meeting.m4a --save              # also store it, so `recall transcript` finds it
recall transcribe meeting.m4a --chunk-seconds 30  # feed it in 30 s chunks, the way the app does
recall transcribe meeting.m4a --multilingual      # Parakeet v3: 25 European languages, weaker in English
recall transcribe --pending                       # transcribe recorded audio that has no text yet
recall transcript                                 # what was said in the last 30 minutes
recall transcript --since 2h --speaker Me         # only what you said
recall transcript search budget                   # find words in everything said
```

On the microphone the first voice is "Me". Other voices are "Speaker 2", "Speaker 3" and so on, on system audio "Speaker 1" onwards. Names start over when the app restarts. On the heavy tier, Recall labels each stretch of speech again with a slower, more accurate pass when the stretch ends (a pause, 10 minutes, or recording stops), so a name can change up to 10 minutes after it was said. The light tier skips that pass, because it peaked near 1.1 GB of memory on the M5 Max.

Measured on this Mac (M5 Max), 10-minute clips:

| Clip | Whole file | 30 s chunks |
| --- | --- | --- |
| Four-person meeting (AMI), word error | 16.4% | 17.8% |
| One reader (LibriSpeech), word error | 1.8% | 3.6% |
| Meeting, speakers found (4 real) | 4 | 4 |
| Meeting, time taken including model load | 5.0 s | 8.7 s |

Transcripts go through the same redaction as screen text, and card numbers read out digit by digit ("four two four two ...") are masked too. Numbers said in pairs and passwords spelled letter by letter are not caught.

If the model cannot download, or the Mac is offline, the audio stays saved and `recall transcribe --pending` catches up later.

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
- `recall delete --last` also throws away the 5-minute file in progress, but only if Recall.app answers within 3 seconds. If it prints that the app did not confirm, pause first, then delete.
- A display plugged in after recording started is recorded only after the next pause and resume, or a restart.

### Milestone 2: Meaning search

`recall search` now finds things by meaning as well as by words. "when does my plane leave for New York" finds a flight confirmation that says "SFO to JFK", even though the two share no word.

```sh
recall search "when does my plane leave for New York"       # hybrid: words and meaning together
recall search "teeth cleaning" --mode meaning --since 7d     # meaning only
recall search budget --mode keyword --app Numbers            # the milestone 1 search
recall search "the launch date" --kind audio --speaker me    # only what you said
recall search invoice --until yesterday --limit 5 --json
recall index status                                          # how much is indexed, which model
recall index run                                             # index everything now
```

- `--mode` is `hybrid`, `keyword` or `meaning`. Hybrid is the default once the model is downloaded. Before that, search runs keyword only and prints one line saying why.
- `--kind` is `screen`, `audio` or `all`. `--app` only applies to screen text and `--speaker` only to audio, so either one leaves the other kind out.
- `--since` and `--until` take the same forms: `30m`, `2h`, `3d`, `today`, `yesterday` or `2026-11-28`.
- Each result shows its kind, its time, and the app, window and URL (screen) or the speaker (audio).

The first time Recall.app runs, it downloads one small open model from huggingface.co: [potion-base-8M](https://huggingface.co/minishlab/potion-base-8M) (31 MB, MIT) on Macs with less than 16 GB of memory, [bge-small-en-v1.5](https://huggingface.co/BAAI/bge-small-en-v1.5) (134 MB, MIT) on bigger ones. No account, no token. `"transcriptionTier": "light"` in `config.json` picks the small model on any Mac. Models live in `~/Library/Application Support/Recall/models`; delete that folder to remove them. `recall search` never downloads anything. `recall index run` downloads the model if the app has not yet.

The app indexes new screen text and transcripts in the background, about a minute after they stop changing. It waits while your Mac is on battery below 30%. The vectors sit inside the encrypted database, and deleting history deletes them too.

Meaning search needs macOS 15 or newer. On macOS 14 search stays keyword only.

To check the models on your own Mac (this downloads both):

```sh
RECALL_LIVE_EMBEDDINGS=1 swift test --filter LiveMeaningSearch
```

### Milestone 2: Menu bar controls

The menu bar icon shows what Recall is doing, each state with its own shape:

| Icon | Meaning |
| --- | --- |
| Circle with a dot (`record.circle`) | Recording |
| Circle with two bars (`pause.circle`) | Paused by you |
| Circle with a padlock (`lock.circle`) | Paused because the screen is locked |
| Triangle with `!` | Needs the Accessibility permission |
| Octagon with an X | Stopped with an error |
| Clock arrow | Starting |

A small phone next to the icon means call mode is on. Hover over the icon to read the state in words.

The menu has:

- Pause recording, or Resume recording when paused. Pausing stops screen text, audio and the visual record.
- Pause for 15 minutes, and Pause for 1 hour. Recording starts again on its own when the time is up. If Recall quits during a timed pause, it starts paused next time.
- Call mode (record system audio), a checkmark. Off by default.
- Visual record, a checkmark. Off means text only.
- Delete last 5, 15 or 60 minutes. Each asks first, then says what it removed: screen text, transcripts, audio and video.
- One status line per recorder, the number of moments saved, Request permissions…, Open data folder and Quit.

Every switch goes through `control.json`, so `recall pause` and the menu always agree.

Two shortcuts work in any app. Control-Option-Command-R pauses or resumes, and Control-Option-Command-C turns call mode on or off. They need no permission. Change them in `config.json`, or set one to `""` to turn it off:

```json
{
  "hotKeys": {"pause": "ctrl+opt+cmd+R", "callMode": "ctrl+opt+cmd+C"}
}
```

A shortcut is one letter or digit plus at least one of `ctrl`, `opt` and `cmd` (`shift` is allowed too). If another app already owns it, `recall status` says "not registered" next to it, and the menu item still works.

When the screen locks, the screensaver starts, or another user switches in, Recall pauses screen text, audio and video, and starts again when you come back. A pause you chose yourself stays on. When the Mac sleeps, Recall stops every recorder and starts them fresh on wake.

Old audio and video are deleted automatically, at launch and every 6 hours: audio after 30 days, video after the tier's limit (7 or 14 days, see the table above). Screen text and transcripts are never deleted. To run it now:

```sh
recall retention run --dry-run   # says what it would delete
recall retention run
```

`recall status` shows the last run.

### Milestone 2: Server and MCP

Recall can answer other programs on this Mac: a REST API for scripts and an MCP server for AI assistants such as Claude Code and Claude Desktop. It listens on `127.0.0.1` only, so nothing on your network can reach it, and it only reads your history. The one exception is `POST /v1/control`, which can pause recording.

The server in the menu bar app is off until you turn it on in `config.json`:

```json
{"server": {"enabled": true, "port": 3939}}
```

Quit and reopen Recall after changing it. `recall status` shows `Local server: listening on 127.0.0.1:3939`, or why it could not start (for example, another program already uses the port). To try it without changing settings, run it in a terminal instead:

```sh
recall server run              # until Control-C
recall server token            # where the token file is
recall server token --show     # the token itself
recall server rotate-token     # a new token; the old one stops working at once
```

Every request except `/v1/health` needs the token from `<data folder>/server-token`:

```sh
TOKEN=$(cat ~/Recall/server-token)
curl -H "Authorization: Bearer $TOKEN" "http://127.0.0.1:3939/v1/search?q=budget&since=today"
curl -H "Authorization: Bearer $TOKEN" "http://127.0.0.1:3939/v1/timeline?since=2h"
curl -H "Authorization: Bearer $TOKEN" -X POST -d '{"paused": true}' http://127.0.0.1:3939/v1/control
```

| Endpoint | Parameters |
| --- | --- |
| `GET /v1/health` | none, and no token. Returns `{"status": "ok"}` |
| `GET /v1/search` | `q` (required), `mode` (`hybrid`, `keyword`, `meaning`), `kind` (`screen`, `audio`, `all`), `app`, `speaker`, `since`, `until`, `limit` (20, at most 100) |
| `GET /v1/timeline` | `since`, `until`, `limit` (200, at most 1000). Screen text and speech in time order |
| `GET /v1/transcript` | `since`, `until`, `speaker`, `limit` (500, at most 2000) |
| `GET /v1/digest` | `date` like `2026-11-28`. Reads `<data folder>/digests/<date>.md`; 404 until digests exist |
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

Times take `2026-11-28T14:30:00Z`, `2026-11-28`, `today`, `yesterday`, or `30m`, `2h`, `3d` ago. The timeline and transcript show the last hour when you leave out `since`. When a list is cut by `limit`, the answer has `"hasMore": true` and `nextSince`, the time to ask from next. Errors look like `{"error": {"code": "bad_request", "message": "..."}}`.

Requests from web pages are refused, except from the search page this server serves itself, and so is a `Host` header other than `127.0.0.1:<port>` or `localhost:<port>`. To let a page you are building call the server, add its origin: `"server": {"allowedOrigins": ["http://localhost:5173"]}`.

#### Use Recall from Claude Code or Claude Desktop

The MCP server has four tools: `search`, `get_timeline`, `get_transcript` and `get_digest`. The assistant starts `recall mcp` itself; it does not need the menu bar server to be on. Use the `recall` inside Recall.app: it is signed like the app, so it can read the database key without a Keychain prompt. The paths below assume Recall.app is in `/Applications`. If you run it from `build/`, use that path instead.

Claude Code:

```sh
claude mcp add --scope user recall -- /Applications/Recall.app/Contents/MacOS/recall mcp
```

Claude Desktop: open Settings, then Developer, then Edit Config, and add this to `claude_desktop_config.json`. Restart Claude Desktop afterwards.

```json
{
  "mcpServers": {
    "recall": {
      "command": "/Applications/Recall.app/Contents/MacOS/recall",
      "args": ["mcp"]
    }
  }
}
```

With a data folder other than `~/Recall`, add `"env": {"RECALL_DATA_DIR": "/path/to/folder"}` next to `args`, or put `-e RECALL_DATA_DIR=/path/to/folder` before the `--` in the `claude mcp add` line.

If the menu bar server is on, Claude Code can also reach it over HTTP. This copies the token into Claude Code's settings, so run it again after `recall server rotate-token`:

```sh
claude mcp add --scope user --transport http recall-http http://127.0.0.1:3939/mcp \
  --header "Authorization: Bearer $(cat ~/Recall/server-token)"
```

### Milestone 2: Search page

Recall has a search page that opens in your browser. The local server serves it, so the server has to be on (see "Server and MCP" above), or you start one in a terminal:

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

Results come grouped by day. Each shows the time, the app or speaker, the window title and page address when there is one, and a few words with the match marked. Use the up and down arrows to move between results and Enter to open one.

An open result shows:

- The screen at that moment, from the visual record, with Previous and Next buttons and a slider over the frames five minutes either side. Next to each frame is the screen text saved nearest it. Without a visual record for that time, the page says so.
- What was said a minute either side, with speaker labels. For an audio result, its own line is highlighted.

Everything stays on this Mac. The page is plain HTML, CSS and JavaScript shipped inside Recall.app. It loads no fonts, scripts or anything else from the internet, and it only talks to the server on 127.0.0.1.

How the page gets the token: `recall ui` opens `http://127.0.0.1:3939/ui/#ticket=...`. The ticket works once, within two minutes. The page trades it for the server token, keeps the token in that browser tab only and removes the ticket from the address bar. So your browser history, which a browser may sync to its cloud, only ever holds a used ticket. Closing the tab forgets the token. A bookmark or an old link shows "Run `recall ui` again", and so does an open page after `recall server rotate-token`.

How frames are shown: the server decrypts that 5-minute video file into a private temporary file, reads one frame, deletes the file and sends the picture. Nothing is cached, on disk or in the browser.

To try the page on made-up history, without your recordings or the Keychain:

```sh
RECALL_UI_DEMO_PORT=3940 swift test --filter serveASearchPageDemo
```

It prints a one-time link to open within two minutes, serves five moments, a short conversation and an 8-frame video for ten minutes, then deletes it all. Its keys live only in memory.

Known limits:

- Screen text that itself contains `**` is highlighted in the wrong place, because the server marks matches with `**`.
- Every frame decrypts its whole 5-minute file, so the slider fetches a frame only once you stop dragging.
- Times use the browser's clock and time zone.
- The menu has no item for the page yet. `AppDelegate.openSearchPage()` is ready for one.

### Milestone 2: Install and start at login

#### Install

```sh
git clone https://github.com/Harsha0912/recall.git
cd recall
scripts/install.sh
```

The script builds Recall.app, copies it to `~/Applications` and links the `recall` command into `~/.local/bin`. It never uses sudo. If `~/.local/bin` is not on your PATH, it prints the line to add to `~/.zshrc`. At the end it prints the permission steps.

- `--prefix /Applications` installs for every user of the Mac, if you can write there.
- `--app path/to/Recall.app` installs a build you already have instead of building.
- `--bin-dir DIR` puts the `recall` link somewhere else.

Then run `open ~/Applications/Recall.app`. On the first launch a welcome window walks through the three permissions.

#### Upgrade

Pull and run `scripts/install.sh` again. If Recall is running from the install folder, the script stops and asks you to quit it. With `--force` it quits Recall the same way its Quit menu item does, replaces it and opens it again.

Your permissions survive the upgrade. macOS ties each permission switch, and the Keychain's list of programs that may read Recall's keys, to the bundle ID and the signing certificate, not to the file. A new build signed with the same Apple Development certificate is the same app to macOS.

#### Start at login

Turn on "Start Recall when I log in" in the welcome window, or run:

```sh
recall login-item status
recall login-item enable
recall login-item disable
```

This uses Apple's `SMAppService`, so Recall shows up in System Settings, General, Login Items. Sometimes macOS wants you to approve it there first. Then `status` says `requires-approval` and Recall opens that page for you. Use the `recall` that install.sh linked. A copy outside Recall.app, such as `swift run recall`, cannot change the login item and says `not-found`.

#### What each permission is for

| Permission | What Recall does with it | Without it |
| --- | --- | --- |
| Accessibility | Reads the text on your screen so you can search it | No screen text |
| Screen & System Audio Recording | Keeps the visual record and records the other side of calls | No visual record, no call audio |
| Microphone | Records your voice in calls | No microphone audio |

Each step in the welcome window has a button that asks macOS or opens the right page of System Settings. A step turns green once its switch is on. You can skip the window; a missing permission only turns off that part of Recall. The window comes back only if a permission you had not skipped goes missing. "Request permissions…" in the menu asks again any time.

#### Uninstall

```sh
scripts/uninstall.sh
```

It quits Recall, turns off Start at login, and removes Recall.app and the `recall` link. Then it asks whether to delete your history (`~/Recall`) and Recall's two Keychain keys. Anything but `yes` keeps them. `--delete-data` deletes them without asking, `--keep-data` keeps them without asking, and `--dry-run` prints every step and changes nothing. Use the same `--prefix` and `--bin-dir` you installed with.

macOS still remembers the permission switches afterwards. To clear them, run `tccutil reset All io.github.harsha0912.recall` yourself.

#### Troubleshooting

- **A permission is on but Recall acts as if it is off.** Quit Recall from its menu and open it again. Screen Recording always needs this, and macOS offers a Quit & Reopen button for it.
- **The Keychain asks for your password after every build, or the switches stop working.** Your build is signed ad hoc, and install.sh prints a big warning when it is. An ad hoc signature is a fingerprint of the exact file, so each build looks like a new app. Make a free certificate once: open Xcode, Settings, Accounts, add your Apple ID, then Manage Certificates, +, Apple Development. Run `scripts/install.sh` again. You may need to turn each switch off and on one last time.
- **The welcome window does not come back.** It remembers what you skipped in `onboarding.json` in the data folder. Delete that file and reopen Recall.

## Contributing

See CONTRIBUTING.md.

## License

MIT. See LICENSE.
