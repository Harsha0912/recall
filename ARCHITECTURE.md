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
- `Redactor` masks secrets. It passes text through unchanged until the redactor branch lands.
- `HardwareTier` looks at the Mac's memory and picks `light` (under 16 GB) or `heavy`.
- `TranscriptionTier` is the user's setting: `auto`, `light` or `heavy`.

### RecallStorage

Saving and finding moments.

- `KeyStore` is a protocol: "something that can read and write the database key". A protocol only lists what a type must do, not how.
- `InMemoryKeyStore` keeps the key in memory, for tests.
- Coming next: `KeychainKeyStore` for the real app, and `MomentStore` for the SQLCipher database with its FTS5 index.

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
