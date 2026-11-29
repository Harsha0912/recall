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
recall search meet* --app Safari          # * matches the start of a word
recall search invoice --since 2h --limit 5
recall search invoice --since yesterday --json
recall status                             # data folder, moment count, permission
recall permissions                        # how to grant Accessibility
```

`--since` takes `30m`, `2h`, `3d`, `today`, `yesterday` or a date like `2026-11-28`.

You can also capture from a terminal with `recall capture --once` or `recall capture --interval 5`. In a terminal, macOS checks the terminal app's Accessibility permission, not Recall's, so add your terminal to the same list if you want this.

Use the `recall` inside `build/Recall.app`, not `swift run recall`. The `swift run` copy is not signed like the app, so the Keychain asks for your password before it can open the database.

## Pause recording

Quit Recall from its menu (Quit Recall). Nothing is captured while it is not running. Start it again with `open build/Recall.app`. A real Pause item comes later.

## Where your data lives

Everything is in `~/Recall/recall.db`, a SQLCipher database. Every page of the file is encrypted with a random 256-bit key. The key is in your login Keychain as "Recall database key" (service `io.github.harsha0912.recall`, account `database-key`), and it never leaves this Mac. Nothing is sent anywhere.

Before saving, Recall skips password managers, private browser windows and a short list of banking and health sites, and it masks card numbers, API keys, private keys and passwords as `[REDACTED:card]` and so on. ARCHITECTURE.md shows the order these steps run in.

To use a different folder, set `RECALL_DATA_DIR` or pass `--data-dir` to the CLI.

## Uninstall

1. Quit Recall from its menu.
2. Delete `build/Recall.app`, or wherever you moved it, and the `recall` link if you made one.
3. Delete your history: `rm -rf ~/Recall`.
4. Delete the key: open Keychain Access, search for "Recall database key", and delete it. Or run `security delete-generic-password -s io.github.harsha0912.recall -a database-key`. Without the key, an old database can never be opened again, so delete both together.
5. In System Settings, Privacy & Security, Accessibility, select Recall and click the minus button.

## Benchmarks

Numbers will go here once there is something to measure.

| Machine | Tier | CPU while idle | CPU while capturing | Memory | Speech WER |
| --- | --- | --- | --- | --- | --- |
| M2 Air, 8 GB | light | TBD | TBD | TBD | TBD |
| M5 Max, 64 GB | heavy | TBD | TBD | TBD | TBD |

## Known limits

- Apple Silicon only. Intel Macs are not supported.
- Private window detection reads the window title. A browser that does not put "Private" or "Incognito" in the title will not be caught. Add that browser's bundle ID to the exclusion list instead.
- No OCR yet. Apps that do not expose their text to Accessibility are saved with only their window title.
- No Pause item and no search window yet. Quit the app to pause.

## Contributing

See CONTRIBUTING.md.

## License

MIT. See LICENSE.
