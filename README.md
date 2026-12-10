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

Placeholder.

### Milestone 2: Meaning search

Placeholder.

### Milestone 2: Menu bar controls

Placeholder.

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
| `GET /v1/search` | `q` (required), `mode` (`keyword`), `kind` (`screen`, `audio`, `all`), `app`, `speaker`, `since`, `until`, `limit` (20, at most 100) |
| `GET /v1/timeline` | `since`, `until`, `limit` (200, at most 1000). Screen text and speech in time order |
| `GET /v1/transcript` | `since`, `until`, `speaker`, `limit` (500, at most 2000) |
| `GET /v1/digest` | `date` like `2026-11-28`. Reads `<data folder>/digests/<date>.md`; 404 until digests exist |
| `POST /v1/control` | body `{"paused": true}`, `{"callMode": false}` or both |
| `POST /mcp` | MCP over HTTP, same token |

Times take `2026-11-28T14:30:00Z`, `2026-11-28`, `today`, `yesterday`, or `30m`, `2h`, `3d` ago. The timeline and transcript show the last hour when you leave out `since`. When a list is cut by `limit`, the answer has `"hasMore": true` and `nextSince`, the time to ask from next. Errors look like `{"error": {"code": "bad_request", "message": "..."}}`.

Requests from web pages are refused, and so is a `Host` header other than `127.0.0.1:<port>` or `localhost:<port>`. To let a page you are building call the server, add its origin: `"server": {"allowedOrigins": ["http://localhost:5173"]}`.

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

### Milestone 2: Install and start at login

Placeholder.

## Contributing

See CONTRIBUTING.md.

## License

MIT. See LICENSE.
