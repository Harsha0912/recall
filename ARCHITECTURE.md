# Architecture

This is a tour of the code for someone new to Swift. Read it once before your first PR.

## The big picture

Recall is one Swift package. A package is a folder with a `Package.swift` file that lists its modules. Each module is a folder under `Sources/` and compiles on its own. A module can only use another module if `Package.swift` says it depends on it. That rule keeps the pieces apart, so a change to screen reading cannot break the database by accident.

Tests live under `Tests/`, one folder per module, named `<Module>Tests`.

## The screen path

Every couple of seconds, Recall runs this chain:

```
  RecallScreen            RecallCore            RecallCore          RecallStorage          RecallStorage
 +--------------+      +---------------+      +------------+      +----------------+      +-----------+
 |   snapshot   | ---> |   exclusion   | ---> | redaction  | ---> | encrypted store| ---> |  search   |
 | app, window, |      | password app? |      | mask cards,|      | SQLCipher +    |      | FTS5 full |
 | text, URL    |      | private tab?  |      | keys, etc. |      | Keychain key   |      | text query|
 +--------------+      | blocked site? |      +------------+      +----------------+      +-----------+
                       +---------------+
                              |
                              v
                        dropped, never
                        written anywhere
```

1. **Snapshot.** RecallScreen asks macOS what is in front: the app, the window title, the text on screen and, for browsers, the URL. The result is a `ScreenSnapshot`.
2. **Exclusion.** `ExclusionList` checks the snapshot. Password managers, private browser windows and blocked websites stop here. Nothing about them is saved.
3. **Redaction.** `Redactor` replaces card numbers, API keys, private keys and passwords with a mask. It runs before storage, so secrets never reach the disk, not even encrypted.
4. **Encrypted store.** The cleaned text becomes a `Moment` and goes into a SQLCipher database. SQLCipher is SQLite with encryption. The key is a random 256-bit value kept in the macOS Keychain.
5. **Search.** An FTS5 index inside the same database lets you search moment text, window titles, app names and URLs.

`CapturePipeline` in RecallKit will run steps 1 to 4 in this order. Keeping the order in one place means nobody can save text that skipped redaction.

## The modules

### RecallCore

Plain data and rules. It does not touch the screen, the microphone or the database, which makes it the easiest module to test and the best place to start reading.

- `Moment` is one saved screen moment. Search returns these.
- `RecallConfig` holds the settings: data folder, capture interval, exclusion list, transcription tier.
- `ExclusionList` decides what must never be saved. `exclusionReason` says why (`ExclusionReason`), so the app can show "paused: private window" instead of a silent gap. The starting values live in `ExclusionDefaults.swift`.
- `Redactor` masks secrets with a list of `RedactionRule`s. Each rule is a regex plus an optional check, such as the Luhn checksum for card numbers. To add a rule, add a `static let` in `RedactionRule+BuiltIn.swift` and put it in the `builtIn` list.
- `HardwareTier` looks at the Mac's memory and picks `light` (under 16 GB) or `heavy`.
- `TranscriptionTier` is the user's setting: `auto`, `light` or `heavy`.

### RecallStorage

Saving and finding moments.

- `KeyStore` is a protocol: "something that can read and write the database key". A protocol only lists what a type must do, not how.
- `InMemoryKeyStore` keeps the key in memory, for tests.
- `KeychainKeyStore` keeps the key in the macOS Keychain as a generic password item (service `io.github.harsha0912.recall`, account `database-key`).
- `MomentStore` saves and searches moments. It is the only type that writes SQL for moments.
- `Database` and `Statement` are a thin wrapper over the SQLCipher C functions. They are internal, so other modules cannot run SQL directly.
- `Schema` holds the tables and upgrades old files. The file's `user_version` is the schema version.
- `SearchQuery` turns typed text into a safe FTS5 query by quoting each word.

How the database works:

- The `moments` table holds one row per moment. `moments_fts` is an FTS5 index over text, window title, app name and URL. It is "external content", meaning it points at `moments` instead of keeping a second copy of the text. Three triggers keep it in sync on insert, update and delete.
- Search ranks by `bm25()`, FTS5's relevance score, and shows newer moments first when two match equally well. `snippet()` returns a few words around the match with the match wrapped in `**`.
- The key is 32 random bytes passed as a raw key (`PRAGMA key = "x'...'"`), so SQLCipher skips its slow password-stretching step. A wrong key fails with `StorageError.wrongKey` when the store opens.
- On open, `Database` checks `PRAGMA cipher_version`. Plain SQLite ignores `PRAGMA key` without an error, so this check stops us from writing an unencrypted file by mistake.

### Two programs, one Keychain item

The menu bar app and the `recall` CLI both need the key. macOS decides who may read a Keychain item without asking, and the rules are easy to get wrong:

- `KeychainKeyStore` uses the classic "file-based" login keychain, the default for `SecItem` calls on macOS. Each item there has an access list of trusted programs. The program that creates the item is on the list. Any other program gets a password prompt.
- The access list does not store a file path. It stores the program's "designated requirement", a rule from its code signature. For a program signed with a certificate, that rule is roughly "this identifier, signed by this certificate". It survives rebuilds. For an ad hoc signed or unsigned program, the rule is the exact hash of the binary, so every rebuild looks like a new program and triggers a prompt.
- So a stable signing identity matters more than anything else. The fix we plan for wiring: sign `Recall.app` and the `recall` binary with the same certificate (a self-signed code signing certificate works for local use) and give both the same code signing identifier. Their designated requirements then match, and the Keychain treats them as one program. The other route is to add both programs to the item's access list when it is created, which needs the deprecated `SecAccess` API.
- The newer "data protection" keychain (`kSecUseDataProtectionKeychain`) shares items through keychain access groups instead. Those need a `keychain-access-groups` entitlement with an Apple team ID, which means a paid developer account and provisioning profiles. That rules it out for a free project.
- The `accessible` setting is "after first unlock, this device only", so capture keeps working while the screen is locked and the key never syncs to iCloud or goes into a backup.

### RecallScreen

Reading the screen.

- `ScreenSnapshot` is the raw reading, before exclusion and redaction.
- `ScreenSnapshotProvider` is the protocol for anything that can produce one. Tests use a fake provider, so they never need screen permissions.
- `AccessibilityReader` is the real provider. It asks `NSWorkspace` for the app in front, asks the accessibility API for that app's focused window, then hands the window to `TextWalker`. If the app or window is on the exclusion list, it stops before reading any text.
- `AccessibilityNode` is a protocol for one element in an app's accessibility tree. `AXElementNode` wraps the real macOS element. Tests build a fake tree instead, so all the walking logic runs in CI without permissions.
- `TextWalker` walks the tree and collects visible text. It never reads a password field, drops repeated strings, and stops at the caps in `TextWalkLimits` (depth, element count, characters, time).
- `BrowserURLReader` finds the page address in a browser window. It looks at the window's document, then the web area inside it, then the address bar. It needs no extra permission.
- `ChangeDetector` hashes the app, window title, URL and tidied text. When the hash matches the last saved snapshot, the pipeline can skip it.

To see the reader work on your own Mac, run `RECALL_LIVE_AX=1 swift test --filter LiveAccessibility`. It prints what it read from the front app and every open browser. Your terminal app needs the Accessibility permission (System Settings, Privacy & Security, Accessibility).

### RecallAudio (milestone 2)

Audio capture and speech-to-text. For now it holds the `TranscriptionEngine` protocol and `chooseEngineTier`, which turns the user's setting and the Mac's tier into the engine to run.

### RecallServer (milestone 2)

A web server on `127.0.0.1` only, with a REST API and an MCP server so other tools can search your history. Empty for now.

### RecallKit

The wiring shared by the app and the CLI. `CapturePipeline` will live here.

### RecallApp and RecallCLI

The two programs people run.

- `RecallApp` is the menu bar app. Right now it shows an icon with a menu that has the version and Quit.
- `RecallCLI` builds the `recall` command. It uses Apple's swift-argument-parser library to read command-line options. Try `swift run recall --help`.

## Swift words you will see

- **struct**: a value type. Copying one gives you a separate copy. Most of our data types are structs.
- **enum**: a type with a fixed set of cases, like `light` and `heavy`.
- **protocol**: a list of methods a type promises to have. We use them so tests can swap in fakes.
- **`public`**: other modules can see it. Without `public`, only the same module can.
- **`Sendable`**: safe to pass between threads. Swift 6 checks this when you build.
- **`Codable`**: can be turned into JSON and back.
- **`throws`**: the function can fail. Callers write `try` in front of the call.
