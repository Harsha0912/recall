# Recall

Recall records what is on your Mac's screen, and later what you hear, so you can search it. It is free and open source, runs on Apple Silicon, and keeps everything on your Mac. There are no accounts, no cloud, no telemetry and nothing to pay for.

It is a self-hosted alternative to [Screenpipe](https://github.com/screenpipe/screenpipe). We wrote it from scratch in Swift. DECISIONS.md explains why.

## Status

Early. This is the foundation: the package layout, the shared types, docs and CI. Recall does not capture anything yet.

Milestone 1 is screen text: capture, redaction, an encrypted database and search. Milestone 2 adds audio, transcription and a local API.

## Install

Not ready yet. Once there is a release, you will download `Recall.app`, drag it to Applications and grant Accessibility permission when asked.

To build from source today you need macOS 14 or newer on Apple Silicon and Xcode 16 or newer:

```sh
git clone https://github.com/Harsha0912/recall.git
cd recall
swift build
swift run recall --help
```

## Uninstall

To be written. It will cover quitting the app, deleting `Recall.app`, deleting `~/Recall` and removing the Keychain entry.

## Pause recording

To be written. The plan is a Pause item in the menu bar menu and a `recall pause` command.

## Where your data lives

Everything will go in `~/Recall`. The plan is a SQLCipher-encrypted database with its key in your macOS Keychain. Nothing leaves your Mac.

Recall will skip password managers and private browser windows, and mask card numbers, API keys and passwords before saving. ARCHITECTURE.md shows the order these steps run in.

## Benchmarks

Numbers will go here once there is something to measure.

| Machine | Tier | CPU while idle | CPU while capturing | Memory | Speech WER |
| --- | --- | --- | --- | --- | --- |
| M2 Air, 8 GB | light | TBD | TBD | TBD | TBD |
| M5 Max, 64 GB | heavy | TBD | TBD | TBD | TBD |

## Known limits

- Apple Silicon only. Intel Macs are not supported.
- Private window detection reads the window title. A browser that does not put "Private" or "Incognito" in the title will not be caught. Add that browser's bundle ID to the exclusion list instead.
- No capture yet. See Status.

## Contributing

See CONTRIBUTING.md.

## License

MIT. See LICENSE.
