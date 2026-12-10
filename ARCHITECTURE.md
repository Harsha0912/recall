# Architecture

This is a tour of the code for someone new to Swift. Read it once before your first PR.

## The big picture

Recall is one Swift package. A package is a folder with a `Package.swift` file that lists its modules. Each module is a folder under `Sources/` and compiles on its own. A module can only use another module if `Package.swift` says it depends on it. That rule keeps the pieces apart, so a change to screen reading cannot break the database by accident.

Tests live under `Tests/`, one folder per module, named `<Module>Tests`.

## The screen path

Every couple of seconds, Recall runs this chain:

```
  RecallScreen          RecallCore          RecallScreen        RecallCore          RecallStorage
 +--------------+    +---------------+    +-------------+    +------------+    +----------------+
 |   snapshot   | -> |   exclusion   | -> | change check| -> | redaction  | -> | encrypted store|
 | app, window, |    | password app? |    | same as the |    | mask cards,|    | SQLCipher +    |
 | text, URL    |    | private tab?  |    | last saved? |    | keys, etc. |    | Keychain key   |
 +--------------+    | blocked site? |    +-------------+    +------------+    +----------------+
                     +---------------+           |                                   |
                            |                    v                                   v
                            v              skipped, the                        FTS5 search
                      dropped, never       screen did not
                      written anywhere     change
```

1. **Snapshot.** RecallScreen asks macOS what is in front: the app, the window title, the text on screen and, for browsers, the URL. The result is a `ScreenSnapshot`.
2. **Exclusion.** `ExclusionList` checks the snapshot. Password managers, private browser windows and blocked websites stop here. A browser page whose address cannot be read stops here too, because we cannot tell whether its site is blocked. Nothing about them is saved.
3. **Change check.** `ChangeDetector` compares the snapshot with the last one saved. If nothing changed, the pipeline stops, so a still screen does not fill the database with copies. If the same window only grew, such as a chat reply streaming in, `MomentMerge` says to update the last saved moment instead of adding a new one.
4. **Redaction.** `Redactor` replaces card numbers, API keys, private keys and passwords with a mask, in the text, the window title and the URL. It runs before storage, so secrets never reach the disk, not even encrypted.
5. **Encrypted store.** The cleaned text becomes a `Moment` and goes into a SQLCipher database. SQLCipher is SQLite with encryption. The key is a random 256-bit value kept in the macOS Keychain.
6. **Search.** An FTS5 index inside the same database lets you search moment text, window titles, app names and URLs.

`CapturePipeline` in RecallKit runs steps 1 to 5 in this order. The app and the CLI both call it, so nobody can save text that skipped redaction. `captureOnce()` returns a `CaptureOutcome` (saved, updated, excluded with a reason, unchanged, or nothing on screen), so every skipped snapshot has a reason you can print.

## The modules

### RecallCore

Plain data and rules. It does not touch the screen, the microphone or the database, which makes it the easiest module to test and the best place to start reading.

- `Moment` is one saved screen moment. Search returns these.
- `RecallConfig` holds the settings: data folder, capture interval, exclusion list, transcription tier.
- `UserSettings` is what a person can put in `<data folder>/config.json`: extra apps and sites to skip, and the capture interval. It is added on top of the defaults. A misspelled key is an error, so a typo cannot quietly leave a bank unblocked.
- `ExclusionList` decides what must never be saved. `exclusionReason` says why (`ExclusionReason`), so the app can show "paused: private window" instead of a silent gap. The starting values live in `ExclusionDefaults.swift`.
- `Redactor` masks secrets with a list of `RedactionRule`s. Each rule is a regex plus an optional check, such as the Luhn checksum for card numbers. The rules live in `RedactionRule+BuiltIn.swift` (API keys), `+PrivateKeys`, `+URLs`, `+Passwords` and `+Cards`. To add one, write a `static let` in the right file and put it in the `builtIn` list. Every repeat in a regex needs an upper bound or a fixed anchor before it, or a page of odd text can take a minute to redact. `RedactorPerformanceTests` feeds each rule 50,000 characters of hostile text and fails if it takes 2 seconds.
- `HardwareTier` looks at the Mac's memory and picks `light` (under 16 GB) or `heavy`.
- `TranscriptionTier` is the user's setting: `auto`, `light` or `heavy`.
- `WebSearch` reads the words typed into a web search back out of a saved page address, such as `swift actors` from `google.com/search?q=swift+actors`. It knows the common search engines plus YouTube, GitHub, Stack Overflow and Wikipedia.

### RecallStorage

Saving and finding moments.

- `KeyStore` is a protocol: "something that can read and write the database key". A protocol only lists what a type must do, not how.
- `InMemoryKeyStore` keeps the key in memory, for tests.
- `KeychainKeyStore` keeps the key in the macOS Keychain as a generic password item (service `io.github.harsha0912.recall`, account `database-key`).
- If `recall.db` already holds data but the key store has no key, `MomentStore` throws `keyMissingForExistingDatabase` instead of making a new key, because a new key can never open the old file.
- `MomentStore` saves and searches moments. It is the only type that writes SQL for moments.
- `Database` and `Statement` are a thin wrapper over the SQLCipher C functions. They are internal, so other modules cannot run SQL directly.
- `Schema` holds the tables and upgrades old files. The file's `user_version` is the schema version. Version 2 added `moments.updated_at`. The doc comment in `Schema.swift` sketches version 3, the `frames` table for the visual record.
- `SearchQuery` turns typed text into a safe FTS5 query. Each typed word becomes one quoted phrase, with punctuation turned into spaces, so `github.com` searches for `"github com"`, the two tokens the index stores.
- Each connection waits up to 5 seconds when another one is writing (`sqlite3_busy_timeout`), so the app and `recall capture` can share the file.

How the database works:

- The `moments` table holds one row per moment. `moments_fts` is an FTS5 index over text, window title, app name and URL. It is "external content", meaning it points at `moments` instead of keeping a second copy of the text. Three triggers keep it in sync on insert, update and delete.
- Search ranks by `bm25()`, FTS5's relevance score, and shows newer moments first when two match equally well. `snippet()` returns a few words around the match with the match wrapped in `**`.
- The key is 32 random bytes passed as a raw key (`PRAGMA key = "x'...'"`), so SQLCipher skips its slow password-stretching step. A wrong key fails with `StorageError.wrongKey` when the store opens.
- On open, `Database` checks `PRAGMA cipher_version`. Plain SQLite ignores `PRAGMA key` without an error, so this check stops us from writing an unencrypted file by mistake.

### Two programs, one Keychain item

The menu bar app and the `recall` CLI both need the key. macOS decides who may read a Keychain item without asking, and the rules are easy to get wrong:

- `KeychainKeyStore` uses the classic "file-based" login keychain, the default for `SecItem` calls on macOS. Each item there has an access list of trusted programs. The program that creates the item is on the list. Any other program gets a password prompt.
- The access list does not store a file path. It stores the program's "designated requirement", a rule from its code signature. For a program signed with a certificate, that rule is roughly "this identifier, signed by this certificate". It survives rebuilds. For an ad hoc signed or unsigned program, the rule is the exact hash of the binary, so every rebuild looks like a new program and triggers a prompt.
- So a stable signing identity matters more than anything else. `scripts/build-app.sh` signs `Recall.app` and the `recall` binary inside it with the same Apple Development certificate and the same identifier, `io.github.harsha0912.recall`. Their designated requirements are then identical, and the Keychain treats them as one program. We checked this on a real Mac: the CLI created the key, the app read it 14 ms after launch, and after a rebuild with a new binary hash the app read it again. No prompt appeared at any step.
- A free Apple ID is enough for an Apple Development certificate (Xcode, Settings, Accounts, Manage Certificates). Without one the script signs ad hoc and prints a warning, and the Keychain asks for your password after every rebuild.
- `swift run recall` and `swift test` run unsigned debug binaries. Tests use `InMemoryKeyStore`, so they never touch the Keychain. Running `swift run recall search ...` against the real data does read the Keychain, and macOS asks for your password because that binary is not on the access list. Use `build/Recall.app/Contents/MacOS/recall` instead.
- The newer "data protection" keychain (`kSecUseDataProtectionKeychain`) shares items through keychain access groups instead. Those need a `keychain-access-groups` entitlement with an Apple team ID, which means a paid developer account and provisioning profiles. That rules it out for a free project.
- Because the item is in the file-based login keychain, `kSecAttrAccessible` does nothing there, so we do not set it. The item never syncs to iCloud. It does sit in `~/Library/Keychains/login.keychain-db`, an ordinary file that Time Machine backs up, encrypted with your login password. Someone with your backup and your login password could read the key, and with it the backed up `recall.db`.

### RecallScreen

Reading the screen.

- `ScreenSnapshot` is the raw reading, before exclusion and redaction.
- `ScreenSnapshotProvider` is the protocol for anything that can produce one. Tests use a fake provider, so they never need screen permissions.
- `AccessibilityReader` is the real provider. It asks `NSWorkspace` for the app in front, asks the accessibility API for that app's focused window, then hands the window to `TextWalker`. If the app or window is on the exclusion list, it stops before reading any text.
- `AccessibilityNode` is a protocol for one element in an app's accessibility tree. `AXElementNode` wraps the real macOS element. Tests build a fake tree instead, so all the walking logic runs in CI without permissions.
- `TextWalker` walks the tree and collects visible text. It never reads a password field, drops repeated strings, and stops at the caps in `TextWalkLimits` (depth, element count, characters, time).
- `BrowserURLReader` finds the page address in a browser window. It looks at the window's document, then, in one walk, for the web area inside it and the address bar. The walk stops after 2,000 elements or 200 ms. It needs no extra permission. When it finds no address, the reader skips the page text and the pipeline drops the snapshot.
- `ChangeDetector` hashes the app, window title, URL and tidied text. When the hash matches the last saved snapshot, the pipeline can skip it.
- `FrameSource` and `CapturedFrame` are an empty sketch for the visual record in milestone 2. Nothing implements them yet.

To see the reader work on your own Mac, run `RECALL_LIVE_AX=1 swift test --filter LiveAccessibility`. It prints what it read from the front app and every open browser. Your terminal app needs the Accessibility permission (System Settings, Privacy & Security, Accessibility).

### RecallAudio (milestone 2)

Audio capture and speech-to-text. For now it holds the `TranscriptionEngine` protocol and `chooseEngineTier`, which turns the user's setting and the Mac's tier into the engine to run.

### RecallServer (milestone 2)

A web server on `127.0.0.1` only, with a REST API and an MCP server so other tools can search your history. Empty for now.

### RecallKit

The wiring shared by the app and the CLI.

- `CapturePipeline` runs the screen path above. `CapturePipeline.live(config:)` builds the real one: `AccessibilityReader`, the database in the data folder, and the key from the Keychain.
- `MomentStore.open(in:)` creates the data folder (0700) and opens `recall.db` inside it. The database and its `-wal` and `-shm` files are 0600. `openExisting(in:)` returns nil when there is no database, so `recall search` and `recall status` never create files or a Keychain key.
- `ConfigFile` reads `config.json` and builds the `RecallConfig` the app and the CLI run with.
- `MomentMerge` decides when a growing window updates the last moment instead of adding one.
- `AppStatus` and `AppStatusFile` read and write `app-status.json`, where the menu bar app says what it is doing.
- `DataDirectory` picks the data folder: the `--data-dir` flag, then the `RECALL_DATA_DIR` environment variable, then `~/Recall`.
- `SinceParser` reads `--since` values like `2h`, `today` or `2026-11-28`.
- `SearchResultFormatter` turns search hits into the text or JSON that `recall search` prints.

### RecallApp and RecallCLI

The two programs people run.

- `RecallApp` is the menu bar app. A timer calls `CaptureWorker` every `captureInterval` seconds (2 by default). `CaptureWorker` is an actor, so the capture runs on a background thread and the menu never freezes while another app's accessibility tree is read. The worker opens the database once at launch and counts the moments once; after that it adds one per saved moment. If opening fails, the app stops and shows the error with a Retry item, instead of trying every tick, which could mean a Keychain prompt every 2 seconds. The timer runs in the common run loop modes, so it keeps firing while the menu is open. The menu shows "Recording" or "Needs Accessibility permission", the moment count, a link to the Accessibility settings, and Quit. The app also writes `app-status.json` in the data folder (pid, version, Accessibility trust, state, last capture) on launch, on each change and every 30 seconds, because `recall status` runs in a terminal and cannot ask macOS about Recall.app's permission. The app writes one log line per capture, never the captured text. Watch it with `log stream --predicate 'subsystem == "io.github.harsha0912.recall"'`.
- `RecallCLI` builds the `recall` command with Apple's swift-argument-parser library. Each subcommand has its own file: `search`, `capture`, `status`, `config`, `permissions` and `version`. Try `recall --help`.

### Packaging

`scripts/build-app.sh` builds release binaries and puts them together:

```
build/Recall.app/Contents/
  Info.plist                    bundle ID, version, LSUIElement (no Dock icon)
  MacOS/RecallApp               the menu bar app
  MacOS/recall                  the CLI
  Frameworks/SQLCipher.framework
```

SQLCipher is a dynamic framework, so the script adds `@executable_path/../Frameworks` to both binaries' search paths with `install_name_tool`. Then it signs from the inside out: framework, CLI, app. With a real certificate it turns on the hardened runtime too. The top of the script explains why signing decides whether permissions survive a rebuild.

## Planned: visual record

Milestone 2 adds the exact pixels of a past moment beside the text (GitHub issue #22). Text stays the search source. The plan:

- One ScreenCaptureKit stream per display. A frame is kept only when the screen changed.
- Excluded apps and private windows are left out by `SCContentFilter`, so their pixels are never captured, not blurred afterwards.
- Kept frames go into HEVC video segments of about 5 minutes, each encrypted with CryptoKit.
- A `frames` table (schema version 3) maps a time to a segment file and an offset, and to the text moment captured at that time.
- Pause and "delete the last 5, 15 or 60 minutes" delete the matching video too.

What exists today is only room for it: the `FrameSource` protocol and the migration sketch in `Schema.swift`. DECISIONS.md has the reasoning.

## Swift words you will see

- **struct**: a value type. Copying one gives you a separate copy. Most of our data types are structs.
- **enum**: a type with a fixed set of cases, like `light` and `heavy`.
- **protocol**: a list of methods a type promises to have. We use them so tests can swap in fakes.
- **`public`**: other modules can see it. Without `public`, only the same module can.
- **`Sendable`**: safe to pass between threads. Swift 6 checks this when you build.
- **`Codable`**: can be turned into JSON and back.
- **`throws`**: the function can fail. Callers write `try` in front of the call.
