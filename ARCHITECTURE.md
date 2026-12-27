# Architecture

This is a tour of the code for someone new to Swift. Read it once before your first PR.

## The big picture

Recall is one Swift package. A package is a folder with a `Package.swift` file that lists its modules. Each module is a folder under `Sources/` and compiles on its own. A module can only use another module if `Package.swift` says it depends on it. That rule keeps the pieces apart, so a change to screen reading cannot break the database by accident.

Tests live under `Tests/`, one folder per module, named `<Module>Tests`. `Tests/RecallTestHelper` is a small program the storage tests run, not a test folder.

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
3. **Change check.** `ChangeDetector` compares the snapshot with the last one saved. If nothing changed, the pipeline stops, so a still screen does not fill the database with copies. If the same window only grew, such as a chat reply streaming in, `MomentMerge` says to update the last saved moment instead of adding a new one. If carrying earlier lines would take the merged text past 20,000 characters, the next moment stores only new lines. A growing window that retains its full history can still update in place.
4. **Redaction.** `Redactor` replaces card numbers, PINs, security codes, API keys, private keys and passwords with a mask, in the text, the window title and the URL. It runs before storage, so masked secrets never reach the disk as text, not even encrypted. It cannot mask pixels: a secret shown in an app that is not excluded is still in the video (README, "Known limits").
5. **Encrypted store.** The cleaned text becomes a `Moment` and goes into a SQLCipher database. SQLCipher is SQLite with encryption. The key is a random 256-bit value kept in the macOS Keychain.
6. **Search.** An FTS5 index inside the same database lets you search moment text, window titles, app names and URLs.

When a window that passed step 2 gives fewer than 20 letters of Accessibility text, `CapturePipeline` may put text read by OCR from the visual record's frames in its place, marked `ocr`. Steps 3 to 5 then run on that text exactly as on Accessibility text. "Text from the visual record's frames (OCR)" below has the details.

`CapturePipeline` in RecallKit runs steps 1 to 5 in this order. The app and the CLI both call it, so nobody can save text that skipped redaction. `captureOnce()` returns a `CaptureOutcome` (saved, updated, excluded with a reason, unchanged, or nothing on screen), so every skipped snapshot has a reason you can print.

## The modules

`Package.swift` lists one target per folder. Each entry below names the target, what it holds and what it depends on. A target can only import the ones it lists.

### RecallCore

Depends on nothing. Plain data and rules. It does not touch the screen, the microphone or the database, which makes it the easiest module to test and the best place to start reading.

- `Moment` is one saved screen moment. Search returns these.
- `RecallConfig` holds the settings: data folder, capture interval, exclusion list, transcription tier, visual record, audio, server and shortcuts.
- `UserSettings` is what a person can put in `<data folder>/config.json`. It is added on top of the defaults. A misspelled key is an error, so a typo cannot quietly leave a bank unblocked. `MediaSettings.swift`, `ServerSettings` and `HotKeySettings` hold the nested parts.
- `ExclusionList` decides what must never be saved. `exclusionReason` says why (`ExclusionReason`), so the app can show "paused: private window" instead of a silent gap. The starting values live in `ExclusionDefaults.swift`.
- `Redactor` masks secrets with a list of `RedactionRule`s. Each rule is a regex plus an optional check, such as the Luhn checksum for card numbers. The rules live in `RedactionRule+BuiltIn.swift` (API keys), `+PrivateKeys`, `+URLs`, `+Passwords` and `+Cards`. To add one, write a `static let` in the right file and put it in the `builtIn` list. Every repeat in a regex needs an upper bound or a fixed anchor before it, or a page of odd text can take a minute to redact. `RedactorPerformanceTests` feeds each rule 50,000 characters of hostile text and fails if it takes 2 seconds.
- `HardwareTier` looks at the Mac's memory and picks `light` (under 16 GB) or `heavy`. `TranscriptionTier` is the user's setting: `auto`, `light` or `heavy`. `TierDefaults` holds every per-tier number in one table.
- `RecordingState` holds the switches in `control.json`, and `CaptureSource` is the protocol every recorder follows. "Shared pieces" below explains both.
- `WebSearch` reads the words typed into a web search back out of a saved page address, such as `swift actors` from `google.com/search?q=swift+actors`. It knows the common search engines plus YouTube, GitHub, Stack Overflow and Wikipedia.

### RecallStorage

Depends on RecallCore and SQLCipher (the `SQLCipher.swift` package). The encrypted database, the encrypted media files and the keys that unlock them.

- `KeyStore` is a protocol: "something that can read a key and add one that is not there yet". A protocol only lists what a type must do, not how. There is no way to replace a saved key, because data written with the old key would become unreadable.
- `InMemoryKeyStore` keeps keys in memory, for tests. The Keychain store lives in its own module, RecallKeychain, so nothing in RecallStorage or its tests can reach the Keychain.
- `ProcessLock` is an exclusive `flock` on a small file in the data folder. Making a key holds `recall.db-keys.lock`, and opening the database holds `recall.db-schema.lock`, so two programs starting together never make two keys or run a schema step twice.
- `RecallDatabase` opens `recall.db` once and hands out the stores: `moments`, `audioSegments`, `transcripts`, `video` and `embeddings`. `RecallDatabase.open(in:)` creates the data folder (0700) and opens `recall.db` inside it. On first launch it creates the file exclusively and closes the descriptor under the schema lock. A delayed opener leaves the winning file intact. It releases that lock before key lookup and reacquires it for the SQLite connection. The database and its `-wal` and `-shm` files are 0600. `openExisting(in:)` returns nil when there is no database, so `recall search` and `recall status` never create files or a Keychain key.
- If `recall.db` already holds data but the key store has no key, opening throws `keyMissingForExistingDatabase` instead of making a new key, because a new key can never open the old file.
- Every connection runs `PRAGMA checkpoint_fullfsync = ON`, so merging the journal into the database waits until the drive has stored it. In a simulated sudden stop this kept the database whole, but the last few saves could still be lost (`docs/decisions/2026-12-22-flush-each-journal-merge.md`). It also runs `PRAGMA secure_delete = ON`. After deleting text, `purgeDeletedContent` rewrites both keyword indexes in full and runs a TRUNCATE checkpoint, which empties the WAL. It reports success only when both are done. DECISIONS.md has the measurements.
- `MediaSweep` removes media files no row points at, crash leftovers (`.partial` files) and old playback copies, never a file changed in the last 15 minutes. A recording from before `recall.db` was created, or from before a restore from the full backup, belongs to an earlier history, so the sweep leaves it alone. `EarlierHistory` finds those, `HistoryStart` reads the file's creation date and sets it when Recall builds a new history in an emptied file, and when a restore prepares the database (`docs/decisions/2026-12-22-keep-recordings-from-an-earlier-history.md`). After a restore it also reads the time in `full-backup-source.json`. Files from the first two days or so, and files put into their folder later, then also count as an earlier history's (`docs/decisions/2026-12-25-keep-recordings-put-back-after-a-restore.md`).
- `MomentStore` saves and searches moments. It is the only type that writes SQL for moments. `AudioSegmentStore`, `TranscriptStore`, `VideoStore` and `EmbeddingStore` do the same for their tables.
- `Database` and `Statement` are a thin wrapper over the SQLCipher C functions. They are internal, so other modules cannot run SQL directly.
- `Schema` holds the tables and upgrades old files. The file's `user_version` is the schema version. Version 1 is the `moments` table and its search index. Version 2 added `moments.updated_at`. Version 3 added the media tables (`Schema+Media.swift`). Version 4 added the meaning search vectors (`Schema+Embeddings.swift`).
- `SearchQuery` turns typed text into a safe FTS5 query. Each typed word becomes one quoted phrase, with punctuation turned into spaces, so `github.com` searches for `"github com"`, the two tokens the index stores.
- `EncryptedFileStore` writes and reads encrypted audio and video files, and `MediaFolder` deletes them without needing the key. `CaptureContext` is what every recorder gets at start. "Shared pieces" below describes both.
- Each connection waits up to 5 seconds when another one is writing (`sqlite3_busy_timeout`), so the app and `recall capture` can share the file.

How the database works:

- The `moments` table holds one row per moment. `moments_fts` is an FTS5 index over text, window title, app name and URL. It is "external content", meaning it points at `moments` instead of keeping a second copy of the text. Three triggers keep it in sync on insert, update and delete.
- Search ranks by `bm25()`, FTS5's relevance score, and shows newer moments first when two match equally well. `snippet()` returns a few words around the match with the match wrapped in `**`.
- The key is 32 random bytes passed as a raw key (`PRAGMA key = "x'...'"`), so SQLCipher skips its slow password-stretching step. A wrong key fails with `StorageError.wrongKey` when the store opens.
- On open, `Database` checks `PRAGMA cipher_version`. Plain SQLite ignores `PRAGMA key` without an error, so this check stops us from writing an unencrypted file by mistake.

### RecallKeychain

Depends on RecallStorage. `KeychainKeyStore` keeps each key in the macOS Keychain as a generic password item: service `io.github.harsha0912.recall`, account `database-key` for the database and `media-key` for media files. `RECALL_KEYCHAIN_SERVICE` changes the service name in every program, for tests with throwaway keys. Adding a key uses SecItemAdd only, and errSecDuplicateItem means another process saved its key first, so that key is kept. The SecItem calls go through `KeychainCalls`, so tests pass fakes and never touch the real Keychain.

### RecallDrive

Depends only on Foundation, CryptoKit and Network. A small Google Drive client for the opt-in full backup and the older archive of video and audio: `DriveClient` uploads a file into Drive's hidden app folder (`appDataFolder`), lists and deletes files there. An upload counts only when the size and MD5 that Drive reports match the file on the Mac; otherwise the copy on Drive is deleted and the upload fails. `download` saves a copy to a hidden `.partial` file next to its destination and moves it into place only when its size and MD5 match what Drive reports, and never over a file that is already there. It takes the access token from a closure and sends requests through `DriveTransport`, so tests use a fake and need no network. `MediaArchiver`, `MediaRestorer` and `DriveBackupStore` in RecallKit are its only callers. `GoogleSignIn` builds the sign-in address (PKCE, `drive.appdata` scope only), checks the answer's `state`, and builds the token and refresh requests. `GoogleClient.fromInfo` reads the client ID and secret that `scripts/build-app.sh` puts in Info.plist; a build without them has no Drive sign-in. `DriveSession` finishes a sign-in, keeps the refresh token in a `TokenVault` (the Keychain item `google-refresh-token`, through `TokenVault.keychain` in RecallKit), hands `DriveClient` a cached access token and refreshes it a minute before it expires. Only Google's `invalid_grant` answer forgets the refresh token; other errors keep it for the next try. `SignInReceiver` listens on 127.0.0.1 at a port the system picks, for the one browser request that carries Google's answer; it is the sign-in's `redirect`, turns away any other request and stops when the sign-in ends.

### RecallScreen

Depends on RecallCore and RecallStorage. Reading the screen, and the visual record.

- `ScreenSnapshot` is the raw reading, before exclusion and redaction.
- `ScreenSnapshotProvider` is the protocol for anything that can produce one. Tests use a fake provider, so they never need screen permissions.
- `AccessibilityReader` is the real provider. It asks `NSWorkspace` for the app in front, asks the accessibility API for that app's focused window, then hands the window to `TextWalker`. If the app or window is on the exclusion list, it stops before reading any text. It reads the window title again after reading the page. If the title changed, it reads once more with the new title, and if it changes again it saves nothing, so an old page's title is never paired with a new page's address (`docs/decisions/2026-12-15-read-the-window-title-again-after-the-page.md`).
- `AccessibilityNode` is a protocol for one element in an app's accessibility tree. `AXElementNode` wraps the real macOS element. Tests build a fake tree instead, so all the walking logic runs in CI without permissions.
- `TextWalker` walks the tree and collects visible text. It never reads a password field, drops repeated strings, and stops at the caps in `TextWalkLimits` (depth, element count, characters, time).
- `BrowserURLReader` finds the page address in a browser window. It looks at the window's document, then, in one walk, for the web area inside it and the address bar. The walk stops after 2,000 elements or 200 ms. It needs no extra permission. When it finds no address, the reader skips the page text and the pipeline drops the snapshot.
- `ScreenPrivacy.reason` is the privacy rule the screen text pipeline and the visual record share.
- `ChangeDetector` hashes the app, window title, URL and tidied text. When the hash matches the last saved snapshot, the pipeline can skip it.
- `FrameRecorder` keeps the visual record. "Visual record" below describes it.
- `RecentFrames` holds the newest frame of each display that the visual record released and allowed, for OCR. `OCRTextReader` reads text from a picture with Apple's Vision framework, and `VisionTextRecognizer` wraps it behind the `TextRecognizing` protocol so tests use a fake.

To see the reader work on your own Mac, run `RECALL_LIVE_AX=1 swift test --filter LiveAccessibility`. It prints what it read from the front app and every open browser. Your terminal app needs the Accessibility permission (System Settings, Privacy & Security, Accessibility).

### RecallAudioEngine

A small Objective-C target that only RecallAudio uses. It starts and stops the microphone's `AVAudioEngine` and turns an exception from macOS into an error, because Swift can't catch one.

### RecallAudio

Depends on RecallAudioEngine, RecallCore, RecallStorage and FluidAudio (only its `Diarizer` trait). Audio capture and speech to text. `AudioRecorder` records the microphone and system audio, and `TranscriptionPipeline` turns each saved chunk into transcript rows. Only the files in `RecallAudio/Engines` import FluidAudio. "Audio capture" and "Transcription and speaker labels" below describe them.

### RecallEmbeddings

Depends on RecallCore and swift-embeddings (its `Embeddings` product). Turns text into vectors with a local model, for meaning search. It knows nothing about the database. "Meaning search" below describes it.

### RecallKit

Depends on RecallCore, RecallStorage, RecallKeychain, RecallScreen, RecallAudio, RecallEmbeddings and RecallDrive. The wiring shared by the app and the CLI. `KeychainDefaults.swift` adds `RecallDatabase.open(in:)` and friends with the Keychain as the key store, for the app and the CLI.

- `CapturePipeline` runs the screen path above. `CapturePipeline.live(config:)` builds the real one: `AccessibilityReader`, the database in the data folder, and the key from the Keychain.
- `CaptureContext.live(config:)` builds the context the app runs with. Code that only needs moments opens a `RecallDatabase` and uses its `moments`.
- `LiveSources` starts, switches and stops every recorder. `ScreenTextSource` is the screen text recorder. `RecordingControl` keeps the switches in `control.json`, `SavedPause` lets each recorder check the saved pause itself, and `BufferDiscardRequest` is how `recall delete` asks the app to drop what it holds in memory.
- `RecentDeleter` deletes the last N minutes, and `RetentionJob` deletes old audio, video, text and pins and applies the storage limit.
- `MediaArchiver` uploads to Google Drive the media files a retention run would delete. A file already on Drive counts only if Drive's size and MD5 match the file on the Mac. `offload` does a dry run, uploads what it lists, removes from the Mac only the files whose Drive copy is checked, and then runs retention with `keepsMedia`, which deletes no recording rows and no media, so offloaded recordings stay searchable. Files already gone from the Mac are skipped, and the storage budget plans only with files still on the Mac. The app calls neither `offload` nor `backUp` any more, only `forgetPending`. `backUp` uploads every finished recording still on the Mac and keeps it there; a copy already on Drive is trusted by size here, because `offload` checks the MD5 again before anything leaves the Mac.
- `MediaRestorer` brings one media file back from Google Drive when it is missing on the Mac, using the single copy on Drive with the same relative path.
- `OffloadedMedia` runs a restore only when a media file is missing on the Mac, shares one restore between two opens of the same file, and then asks the caller whether the row still exists. If the row was deleted meanwhile, it deletes the restored file and throws `fileNoSuchFile`, so deletion wins.
- `SearchService` runs keyword and meaning search together, and `EmbeddingIndexer` fills in the vectors.
- `ConfigFile` reads `config.json` and builds the `RecallConfig` the app and the CLI run with.
- `MomentMerge` decides when a growing window updates the last moment instead of adding one. It never merges an `ocr` moment into an `accessibility` one or the other way round.
- `OCRFallback` decides when to read a window's text from the visual record's frames, runs one read at a time on its own queue, and remembers the last text per window.
- `AppStatus` and `AppStatusFile` read and write `app-status.json`, where the menu bar app says what it is doing.
- `DataDirectory` picks the data folder: the `--data-dir` flag, then the `RECALL_DATA_DIR` environment variable, then `~/Recall`.
- `Permissions` checks Accessibility, Screen Recording and Microphone, and `LoginItem` turns Start at login on and off.
- `SinceParser` reads `--since` values like `2h`, `today` or `2026-11-28`. `SearchItemFormatter` and `TranscriptFormatter` turn results into the text or JSON the CLI prints.

### RecallServer

Depends on RecallCore, RecallStorage, RecallKit and RecallEmbeddings. A web server on `127.0.0.1` only, with a REST API and an MCP server so other tools can search your history. It uses Apple's Network framework and its own small HTTP code, with no web library. "Server and MCP" below describes it.

### RecallCLI

The `recall` command. Depends on RecallKit, RecallCore, RecallServer, RecallAudio, RecallStorage, RecallKeychain and swift-argument-parser. Each subcommand has its own file: `search`, `index`, `capture`, `status`, `pause`, `resume`, `call-mode`, `delete`, `retention`, `audio`, `transcribe`, `transcript`, `config`, `permissions`, `login-item`, `server`, `mcp`, `visual`, `frame` and `version`. `RecallCommand.swift` lists them. Try `recall --help`.

### RecallApp

The menu bar app. Depends on RecallKit, RecallCore, RecallStorage, RecallServer, RecallEmbeddings, RecallAudio and RecallDrive.

At launch it reads `config.json`, opens the database once (off the main thread, because that reads the Keychain), builds a `LiveSources` list and starts it. If opening fails, the app shows the error with a Retry item. When the failure can clear without the person, such as a full disk or a locked database, `StartupRecovery` also allows another try every 30 seconds. That try never lets the Keychain show a prompt, never creates a database and stops if the file was moved or replaced. Other failures wait for Retry. If `config.json` is missing although there was one, Recall doesn't start and says so (`SettingsFileMark` in RecallStorage). `AppDelegate` owns the lifecycle, `StatusItemController` draws the menu, `AppStatusWriter` writes the `app-status.json` file and `PermissionRequester` runs the "Request permissions…" item. At quit the app stops every source before it exits. The app writes `app-status.json` in the data folder (pid, version, the three permissions, state, last capture, one line per source) on launch, on each change and every 30 seconds, because `recall status` runs in a terminal and cannot ask macOS about Recall.app's permissions. The app writes one log line per capture, never the captured text. Watch it with `log stream --predicate 'subsystem == "io.github.harsha0912.recall"'`.

Google Drive (`AppDelegate+GoogleDrive.swift`) reaches Drive only in a build that has a Google client in Info.plist. The older setting "Keep old video and audio on Google Drive" is the file `google-drive-on` in the data folder (`GoogleDriveSwitch` in RecallKit). Nothing creates that file any more, and Settings shows the setting only while it exists, also in a build without a client. While it does, `RetentionJob.runUnlessHeld` deletes no recordings, text or database copies by age or space, `recall retention run` refuses to delete (a dry run still works), and nothing is uploaded. Every 15 minutes while signed in, the app removes the copies of recordings the person deleted (`forgetOnGoogleDriveIfDue`), never at the same time as a retention run. Those names are in `google-drive-forget` (`DriveForgetList`), which `RecentDeleter` fills from the menu or the CLI. The names are first saved in a file of their own, before the delete commits (`DriveForgetNotes.swift`), so stopping right after it doesn't lose them. The next removal looks in the database whether that delete happened. Turning it off asks whether to keep or delete the copies on Drive and says that the limits apply again. It reads the limits from `config.json` again first, so that ones the person just raised count. Deleting the copies needs at least one that this history knows (`MediaArchiver.deleteEveryCopy`); otherwise nothing is deleted and it asks again. Leaving the copies there writes the date to `google-drive-kept` (`DriveCopiesLeft`). Deletes and cleanups of older recordings then say that a copy may still be on Drive. If copies of deleted recordings can't be removed, it asks once more before it leaves them there.

Back Up Everything (`AppDelegate+FullBackup.swift`) is off until the person connects Google Drive, saves a recovery code and types its end. `FullBackup` in RecallKit then sends the encrypted database, settings and locked keys through `DriveBackupStore`, only to names that start with `backup/`. `full-backup.json` holds whether it is on. The app checks every 15 minutes whether a backup is due, and tries again to finish turning off. Deletes that wait are checked every minute and sent on their own, even right after a failed backup. `copyRecordingsIfDue` runs `FullBackup.copyRecordings` every 15 minutes, right after a delete, and again at once while recordings go through, never together with a backup. No recording is sent before the first database backup has finished. After each round the app checks that the last backup is still whole on Drive. The backup only copies: it doesn't touch `GoogleDriveSwitch`, and cleanup on this Mac works as without it. `fetchFromGoogleDrive` plays a recording that is only on Drive, from the older archive or through `FullBackup.player`. Recall signs out of Google once nothing uses the sign-in any more. On a Mac with no history and no keys, the app waits to open a database until the setup window is closed, so that a restore finds an empty Mac. `FullBackupStatus` in RecallKit decides what the app says about all this. `RestoreChoice` decides when that wait is over, and `start` does nothing while a restore is offered or running, so the automatic retry can't open a database under it. The window that shows the code asks macOS to leave it out of screen sharing, but it can still show. The decision notes `turn-the-full-backup-off-and-remove-its-tables`, `replay-deletions-before-a-restored-history-opens` and `send-the-full-backup-to-google-drive` say how it stays safe.

The moment detail restores an offloaded recording when it is opened. `PanelSearch` carries an `OffloadedMedia` whose restore asks `AppDelegate.googleDriveRestorer` for a `MediaRestorer`; it has one only while Google Drive is on and a session exists. `MomentMovieReader` and the audio player call it just before they read a segment's file, with the same row checks they already make. With no copy on Drive, the read fails and the detail says that Recall couldn't load the frame, or that the audio can't be played. Offline, it says that the recording isn't on this Mac and that Recall couldn't reach Google Drive. "No longer available" is only for something that was deleted. Text stays local, so search works offline either way.

### RecallTestHelper

Depends on RecallStorage and RecallCore. Its folder is `Tests/RecallTestHelper`, not `Sources/`. It is a small program for tests only: the storage tests start several copies at once to race them on one data folder, with keys in a file-backed key store. It does not depend on RecallKeychain, so it cannot touch the Keychain, and it is never shipped in Recall.app.

### RecallProcessTestSupport

Depends on nothing. Its folder is `Tests/RecallProcessTestSupport`. It holds `TestProcess` and `runProcess(_:_:)`, for tests that start a program and wait for it to end: they read its output while it runs, never block a test thread, and after a limit stop only that program and fail with its name and output. Only test targets depend on it, so it is never shipped in Recall.app.

### RecallTestSupport

Depends on RecallServer, RecallStorage and RecallEmbeddings. Its folder is `Tests/RecallTestSupport`. It holds the fakes and helpers the tests share: `HashingEmbeddingEngine`, `KeywordSearch`, `FakeLoginItemService` and `temporaryFolder(_:)`. Only the test targets `RecallEmbeddingsTests`, `RecallKitTests`, `RecallServerTests` and `RecallAppTests` depend on it, so it is never shipped in Recall.app.

### Test targets

Every module has a `<Module>Tests` target under `Tests/`. `RecallStorageTests` also depends on RecallTestHelper so that SwiftPM builds the helper before the tests run. `RecallCLITests` and `RecallAppTests` only check the wiring that has to live in the programs, because the programs keep their logic in RecallKit.

## Two programs, one Keychain item

The menu bar app and the `recall` CLI both need the key. macOS decides who may read a Keychain item without asking, and the rules are easy to get wrong:

- `KeychainKeyStore` uses the classic "file-based" login keychain, the default for `SecItem` calls on macOS. Each item there has an access list of trusted programs. The program that creates the item is on the list. Any other program gets a password prompt.
- The access list does not store a file path. It stores the program's "designated requirement", a rule from its code signature. For a program signed with a certificate, that rule is roughly "this identifier, signed by this certificate". It survives rebuilds. For an ad hoc signed or unsigned program, the rule is the exact hash of the binary, so every rebuild looks like a new program and triggers a prompt.
- So a stable signing identity matters more than anything else. `scripts/build-app.sh` signs `Recall.app` and the `recall` binary inside it with the same Apple Development certificate and the same identifier, `io.github.harsha0912.recall`. Their designated requirements are then identical, and the Keychain treats them as one program. We checked this on a real Mac: the CLI created the key, the app read it 14 ms after launch, and after a rebuild with a new binary hash the app read it again. No prompt appeared at any step.
- A free Apple ID is enough for an Apple Development certificate (Xcode, Settings, Accounts, Manage Certificates). Without one the script signs ad hoc and prints a warning, and the Keychain asks for your password after every rebuild.
- `swift run recall` and `swift test` run unsigned debug binaries. Tests use `InMemoryKeyStore`, a file-backed store in the race helper, or fake SecItem calls, so they never touch the Keychain. Running `swift run recall search ...` against the real data does read the Keychain, and macOS asks for your password because that binary is not on the access list. Use `build/Recall.app/Contents/MacOS/recall` instead.
- The newer "data protection" keychain (`kSecUseDataProtectionKeychain`) shares items through keychain access groups instead. Those need a `keychain-access-groups` entitlement with an Apple team ID, which means a paid developer account and provisioning profiles. That rules it out for a free project.
- Because the item is in the file-based login keychain, `kSecAttrAccessible` does nothing there, so we do not set it. The item never syncs to iCloud. It does sit in `~/Library/Keychains/login.keychain-db`, an ordinary file that Time Machine backs up, encrypted with your login password. Someone with your backup and your login password could read the key, and with it the backed up `recall.db`.

## Packaging

`scripts/build-app.sh` builds release binaries and puts them together:

```
build/Recall.app/Contents/
  Info.plist                    bundle ID, version, LSUIElement (no Dock icon)
  MacOS/RecallApp               the menu bar app
  MacOS/recall                  the CLI
  Frameworks/SQLCipher.framework
```

SQLCipher is a dynamic framework, so the script adds `@executable_path/../Frameworks` to both binaries' search paths with `install_name_tool`. Then it signs from the inside out: framework, CLI, app. With a real certificate it turns on the hardened runtime too. "Signing and the app bundle" below explains why signing decides whether permissions survive a rebuild.

SwiftPM also builds two resource bundles, one for swift-crypto and one for swift-transformers. The app ships neither, because nothing reads them at run time, and the script stops when a new one appears so someone checks. DECISIONS.md says why and how it was tested.

## How the recorders run together

The menu bar app runs three recorders, two helpers and a transcription status line. Each one is in the `LiveSources` list; the recorders and helpers are `CaptureSource`s and follow the same switches in `control.json`, and the status line is only a `StatusSource`.

```
 control.json  <-- recall pause / resume / call-mode / delete, the menu, POST /v1/control
      |
      v
 LiveSources (RecallKit)
   |-- Screen text     ScreenTextSource -> CapturePipeline -> moments
   |-- Audio           AudioRecorder -> AudioSegmentSaver -> TranscriptionPipeline -> transcripts
   |-- Visual record   FrameRecorder -> SegmentEncoder -> SegmentSaver -> video_segments, frames
   |-- Transcription   status line only
   |-- Local server    LocalServer -> ServiceSearch -> SearchService
   `-- Meaning index   EmbeddingIndexer -> moment_embeddings, transcript_embeddings
```

"Delete the last N minutes" first asks every source to drop what it holds in memory (`discardBuffered()`), then `RecentDeleter` deletes the rows in one transaction and the files after. The vectors go with their rows (`ON DELETE CASCADE`). A delete from the menu calls the sources directly. `recall delete` runs in another process, so it writes a request into `control.json` and waits for the app to confirm in `app-status.json`.

## Swift words you will see

- **struct**: a value type. Copying one gives you a separate copy. Most of our data types are structs.
- **enum**: a type with a fixed set of cases, like `light` and `heavy`.
- **protocol**: a list of methods a type promises to have. We use them so tests can swap in fakes.
- **`public`**: other modules can see it. Without `public`, only the same module can.
- **`Sendable`**: safe to pass between threads. Swift 6 checks this when you build.
- **`Codable`**: can be turned into JSON and back.
- **`throws`**: the function can fail. Callers write `try` in front of the call.

## The parts in detail

### Shared pieces

The pieces every recorder builds on. They were written first, so seven people could work at once without editing the same files.

```
   control.json  <-- recall pause / resume / call-mode, the server, the menu
        |
        v  RecordingControl.observe (checks twice a second)
   LiveSources  (RecallKit, started by the app)
        |-- ScreenTextSource  (RecallKit)  screen text
        |-- AudioRecorder     (RecallAudio) -> AudioChunkHandler -> TranscribingChunkHandler
        |-- FrameRecorder     (RecallScreen)
        |-- LocalServer       (RecallServer, added by the app)
        `-- EmbeddingIndexer  (RecallKit, added by the app)
                 |
                 v  each gets one CaptureContext
   RecallDatabase (one SQLCipher connection)      EncryptedFileStore
     moments, audioSegments, transcripts, video     media/<kind>/<day>/*.enc
```

- **One database, many stores.** `RecallDatabase` opens `recall.db` once and hands out `moments`, `audioSegments`, `transcripts`, `video` and `embeddings`. They share the connection, and each call locks it, so recorders on different threads can share them and "delete the last 5 minutes" can change every table in one transaction. `MomentStore(databaseURL:keyStore:)` still works for code that only needs moments.
- **Schema version 3** adds `audio_segments`, `transcript_segments` with its FTS5 index `transcripts_fts`, `video_segments` and `frames`. Times are seconds since 1970. File paths are relative to the data folder. `Database` turns on `PRAGMA foreign_keys` for every connection, so deleting a video segment deletes its frames, deleting audio clears `transcript_segments.audio_segment_id`, and deleting a moment clears `frames.moment_rowid`. Schema version 4 is described under "Meaning search".
- **One overlap rule.** Every store's "from, to" methods use `TimeRange`: a row with a start and an end overlaps `start..<end` when it starts before `end` and ends after `start`. A moment counts from its `timestamp` to its `updatedAt`.
- **Encrypted media files.** `EncryptedFileStore` writes audio and video under `<data folder>/media/<kind>/<yyyy-mm-dd>/`, 0600 files in 0700 folders. The plaintext is cut into 1 MiB chunks, each sealed with AES-GCM and its own random nonce. Each seal also authenticates the file header, the chunk number and a "last chunk" flag, so moved, cut or swapped chunks fail to decrypt. The media key is a second random 256-bit key in the Keychain (account `media-key`), separate from the database key. `LazyMediaFiles` reads it the first time a recorder writes, so a launch that records no media never touches it. `MediaFolder` deletes files without needing the key.
- **Switches.** `RecordingState` (RecallCore) holds `paused`, `callMode`, `visualRecordEnabled`, an optional `microphone` and `discardBuffersRequestedAt`, the last delete request from `recall delete`. `RecordingControl` (RecallKit) keeps it in `control.json` and checks the file twice a second, so the app notices `recall pause` within about a second. A broken file reads as paused. `update` holds `control.json.lock` while it reads, changes and saves, so two processes can't undo each other's change. A change that records more, such as resume or call mode on, fails with a message if the lock stays busy for a quarter of a second or if anyone saved the file after it was asked for. Any other change, such as a pause, is still saved.
- **Capture sources.** `CaptureSource` (RecallCore) is anything the app starts at launch and stops at quit. A type that only reports a status line follows the smaller `StatusSource` instead (see "Status lines and lifecycle"). `LiveSources` hands every source the switches, starts them, follows changes and stops them in reverse order. A source that fails to start is reported and the others keep running. One that does not answer within 10 seconds is set aside so it cannot hold up a pause, a delete or a quit, and gets the current switches when it answers (`docs/decisions/2026-12-22-a-pause-never-waits-for-a-stuck-recorder.md`). Each recorder lives in its own module. A source that holds something in memory also implements `discardBuffered()`, which a delete calls first: `AudioRecorder`, `FrameRecorder` and `ScreenTextSource` do.
- **Context.** Every recorder takes a `CaptureContext` (RecallStorage): the settings, the hardware tier, the database and the media files. Adding something a recorder needs means adding a field there, not changing the app's list.
- **Deleting recent history.** `RecentDeleter` takes the database write lock, deletes the rows in range and discards recent pending media just before commit. It removes saved media in range after commit. A segment that only partly overlaps the range goes whole. `FrontPages` holds in memory which record was in front at each read and when the reading stopped, so `RecallDatabase.findOpenPages` can also find the page that was open when the range began, and the delete removes it. `OpenPage` decides which records saved just before it are the same page. If pictures from before the range remain, `EmptiedPage` leaves a record with only the app and the times, because Timeline finds pictures through it. Every database made with `hiding(_:)`, which all AI-facing code uses, leaves out such records and their pictures. `CapturePipeline` checks before each read that its last record still exists, and saves the page again if a delete removed it. Before it runs, the sources drop what they hold in memory. The menu calls `LiveSources.discardBuffered()` directly. `recall delete` runs in another process, so `BufferDiscardRequest` writes `discardBuffersRequestedAt` into `control.json`, and the app answers by writing the same time as `buffersDiscardedAt` in `app-status.json`. The CLI waits up to 3 seconds. Its answer is `confirmed`, `appNotRunning` (no fresh `app-status.json`, so nothing is in memory) or `noAnswer`, in which case the CLI deletes anyway and tells the user to pause first.
- **Audio contracts.** `AudioChunk` is a finished piece of 16 kHz mono audio from one stream. The recorder hands each chunk to an `AudioChunkHandler`. `TranscriptionEngine.transcribe(samples:)` and `Diarizer.speakerTurns(samples:)` both take one chunk's samples and return times relative to the chunk. Both have `prepare()` to load the model once.
- **Settings.** `config.json` takes `excludedBundleIDs`, `excludedHosts`, `claudeHiddenBundleIDs`, `aiHiddenIntervals`, `claudeHiddenHosts`, `alwaysBrowserBundleIDs`, `neverBrowserBundleIDs`, `recordPrivateWindows`, `storage {budgetGB, textRetentionDays, deleteOldTextWhenFull}`, `captureIntervalSeconds`, `transcriptionTier`, `visualRecord {enabled, resolutionScale, maxFramesPerSecond, retentionDays}`, `audio {retentionDays, multilingual}`, `server {enabled, port, allowedOrigins}` and `hotKeys {pause, callMode, search, context, pin}`. Unknown keys inside them are errors too. `TierDefaults` holds every per-tier number in one table, including `relabelsSpeakers`, which is off on the light tier. `VisualRecordPolicy` and `RetentionPolicy` combine the file with the tier.
- **Permissions.** `Permissions` (RecallKit) checks Accessibility, Screen Recording and Microphone without a dialog, and `Permissions.request` asks for one. Only the app requests. `scripts/build-app.sh` signs the app and the bundled `recall` with `scripts/Recall.entitlements` (the microphone entitlement the hardened runtime needs, because `recall audio record` records too) and adds `NSMicrophoneUsageDescription` to its Info.plist.

### Audio capture

`AudioRecorder` (RecallAudio) is the audio `CaptureSource`. It owns one `StreamRecorder` per stream and turns each on or off when the switches change: the microphone runs unless `paused` or turned off (`recordsMicrophone`), system audio runs only while `recordsSystemAudio`.

```
MicrophoneInput (AVAudioEngine tap)        SystemAudioInput (ScreenCaptureKit)
        |  AudioResampler -> 16 kHz mono Float  |
        v                                       v
 StreamRecorder (mic)                    StreamRecorder (system)
   AudioChunker: ~30 s chunks, cut at a pause after 20 s, skip silent chunks
        |                                       |
        +---------> AudioSegmentSaver <---------+
                      AAC .m4a in memory -> EncryptedFileStore -> encrypted file
                      row in audio_segments
                            |
                            v
                       ChunkQueue (one task) -> AudioChunkHandler (transcription)
```

- **Inputs.** `AudioInput` is the protocol between a device and a `StreamRecorder`. `MicrophoneInput` and `SystemAudioInput` are the real ones. Tests use `FakeAudioInput`, which hands over generated samples, so CI needs no microphone and no permission. Both real inputs check their permission without a dialog (`AVCaptureDevice.authorizationStatus`, `CGPreflightScreenCaptureAccess`) before every start. On a Mac without a microphone, `StreamRecorder` looks for one again every 5 s.
- **Chunking.** `AudioChunker` is a plain value with no threads or files. It judges every 30 ms frame with a `VoiceActivityDetector` (`EnergyVoiceDetector`, which tracks the room's noise floor) only to find a pause to cut at. Every sample lands in exactly one chunk. The numbers live in `ChunkingRules`.
- **Saving.** `AudioSegmentSaver` encodes each chunk with `AACFile` in memory. It writes the encrypted clip into `media/audio/` and inserts the `AudioSegment`. At startup it removes any leftover clips from the temporary folder used by older releases.
- **Handing over.** `ChunkQueue` passes saved chunks, with their `audioSegmentID`, to the `AudioChunkHandler` on its own task, so a slow model never holds up recording. It holds at most 40 chunks. Past that, chunks are still saved but not handed over.
- **Keeping going.** A `StreamRecorder` retries a failed start (for example, another app holds the microphone) after 5 s, doubling to at most 60 s. A device change (`AVAudioEngineConfigurationChange`) saves the open chunk and starts a fresh engine a second later. A missing permission is checked again every 30 s. In the app, sleep stops every source and wake starts it again. `recall audio record` uses `SleepWakeObserver`, which saves the open chunks before sleep and starts again on wake.
- **Forgetting.** Pause drops the open chunks and deletes every clip from the minute before it that has no words yet (`PausedSpeech`, `ChunkQueue.dropWaiting`, docs/decisions/2026-12-22-a-pause-deletes-only-the-last-minute.md). Older clips stay for the catch-up. `AudioRecorder.discardBuffered()` drops what is in memory without stopping, and also drops what the transcription handler holds (its queue and open stretches), for "delete the last N minutes". The chunk being transcribed at that moment still finishes; if its audio was deleted, its transcript is not saved. A clip still being saved when a pause or a delete arrives is dropped too, on either stream (`AudioSaveGate`). Locking the screen saves instead.
- **CLI.** `recall audio record` runs the same `AudioRecorder` with a handler that prints each chunk. `recall audio export` decrypts one clip with `EncryptedFileStore.forEachChunk`. `AudioSegmentStore.segment(id:)` finds the row.

### Transcription and speaker labels

Everything lives in RecallAudio, except the CLI commands and two helpers in RecallKit. Only `RecallAudio/Engines` imports FluidAudio.

```
AudioRecorder --AudioChunk--> TranscribingChunkHandler --> TranscriptionPipeline
                                                              |  one StreamWorker per stream
                                                              v
   queue (4 chunks) --full, audio saved--> stays pending in audio_segments
        |                                          |
        v                                          v  catch-up, when the queue is empty
   ChunkTranscriber:  engine -> live diarizer -> SpeakerAssignment
                      -> SpeakerLabels -> chunk times + startedAt -> TranscriptRedactor
        |
        v
   TranscriptSaver --> transcript_segments (+ transcripts_fts)
        ^
        |  when a stretch closes: break between chunks, 10 minutes, or finishStretches()
   StretchRelabeler: offline diarizer over the stretch -> SpeakerRelabel -> updateSpeakers
```

- `TranscriptionPipeline` is the `AudioChunkHandler`. `handle(_:)` only queues the chunk, so recording never waits on a model. Each stream (mic, system) has its own `StreamWorker` actor, live diarizer and speaker names. Both share the engine and the offline diarizer.
- `StreamWorker` takes chunks one at a time, in order. When its queue is full, a chunk with saved audio stays pending and the catch-up (`StreamWorker+CatchUp.swift`) transcribes it from the encrypted file later. A chunk without saved audio waits for room. Live chunks go before the catch-up, except that clips still waiting for words just before a live chunk are transcribed first.
- `ChunkTranscriber` is the one place that turns samples into rows, so the live path, the catch-up and `recall transcribe` save the same thing. A diarizer failure keeps the text without speakers.
- `SpeakerLabels` numbers voice groups from "Speaker 1" independently on each stream. `SpeakerAssignment` sums the time each speaker overlaps a segment and picks the longest total. When a turn covers only part of a line and another line covers that same part plus more of the turn, the partial match does not count. Missing or blank IDs leave the speaker unset.
- During offline refinement, saving a fractional time as a date can round it slightly. `SpeakerRelabel` uses the original turn offset for every boundary with exactly the same stored timestamp. If several offsets map to that timestamp, it uses the earliest one. The saved times stay unchanged.
- `SpeakerIntroductions` suggests a name alongside a speaker label after a direct introduction. Only plain text transcripts show suggestions. JSON and storage keep the original label.
- `SpeechStretch` keeps the audio since the last break (at most 10 minutes, about 38 MB). `StretchRelabeler` runs the offline diarizer over it, unless the stretch has no line it could rename, or only one that already has a number. `SpeakerRelabel` refines numbered or unknown speakers only on rows saved for that stretch. `TranscriptionPipeline.finishStretches()` closes the open stretches. `AudioRecorder` calls it through `ChunkQueue` and `TranscribingChunkHandler.finishStretches()` when a stream turns off. The offline pass runs only when `TierDefaults.relabelsSpeakers` is on, which is the heavy tier.
- `TranscribedRows` matches each saved row by ID, audio link, stream, times, label and a digest of the text. These checks stay in memory. A worker can recover clips before the live queue delivers them. It keeps the checks by clip ID and file until the matching handoff. As the queue delivers new clips in save order, the worker drops older checks it no longer needs. Discarding buffered work clears them. Chunked file output checks the same fields after any successful speaker updates.
- If the engine returns no text for audio louder than `AudioLevel.soundThreshold`, nothing is saved and the segment stays pending. Silence gets one empty row that marks it done. `TranscriptStore.pendingAudioSegments` finds the segments no row points at.
- `TranscriptSegmentBuilder` cuts the engine's timed words into segments at a pause of 0.6 s, a sentence end, or 15 s.
- `TranscriptRedactor` runs the screen-text `Redactor` and also masks card numbers read out as digit words. It also redacts each segment together with the last words before it on each stream, up to 10 s earlier, so "my password is" followed by a pause still masks the value (docs/decisions/2026-12-14-carry-a-spoken-password-cue-into-the-next-segment.md). `StreamWorker` looks those words up in the database and in `HeardWords`, and first listens to nearby clips that have no words yet (docs/decisions/2026-12-22-match-each-clip-with-the-words-around-it.md).
- `Engines/ParakeetEngine` (Parakeet TDT 0.6B, v2 by default, v3 with `audio.multilingual` in `config.json` or `recall transcribe --multilingual`), `Engines/FluidDiarizer` (live) and `Engines/FluidOfflineDiarizer` (whole files and stretches). `SpeechModels` is the one place that picks them.
- `EncryptedAudioReader` decrypts each saved segment in memory. `AACFile` decodes it as 16 kHz mono for transcription. `AudioFileReader` handles files the user supplies to the CLI.
- RecallKit: `FileTranscriber` runs a file whole or in chunks through the pipeline, and `TranscriptFormatter` prints rows as text or JSON.
- CLI: `TranscribeCommand` and `TranscriptCommand`. `ModelOutputGuard` keeps CoreML's messages off standard output while models run.

To run the real model locally: `RECALL_LIVE_ASR=1 swift test --filter "LiveTranscription|LiveDiarizerMemory"`. It reads `../bench/bench/.cache/clips/ami_60s.wav` unless `RECALL_LIVE_ASR_FILE` names another file, with the reference text in a `.txt` next to it.

### Visual record

`FrameRecorder` (RecallScreen) keeps the screen's pixels next to the text. Text stays what search reads; a hit's time leads to the frame.

```
 ScreenCaptureFrameSource          one SCStream per display, 420v pixels
   filter = CaptureFilterPlan      only apps that are not excluded, minus private windows
        |  ScreenFrame
        v
 FrameRecorder.handle
   LumaThumbnail + FrameKeeper     changed enough? not faster than the cap?
   FrontWindowCheck                private window or blocked site in front? drop
   OpenSegment -> SegmentEncoder   hardware HEVC, fragmented MP4, in memory
        |  every 5 minutes, at quit, at text-only
        v
 SegmentSaver                      EncryptedFileStore (media/video/*.mp4.enc)
                                   video_segments row + one frames row per frame
```

- **Capture.** `ScreenCaptureFrameSource` is an actor with one `DisplayStream` per display. ScreenCaptureKit sends a frame only when the display changed, never faster than `minimumFrameInterval` (1 / the frame rate cap), at the display's pixel size times `resolutionScale`, without the pointer. Frames are `420v`, the format the HEVC encoder takes as is.
- **Privacy by filter.** `CaptureFilterPlan` is a plain function from the running apps, their windows, the browser addresses `BrowserWindowAddresses` read and the `ExclusionList` to the apps to include and the windows to leave out. A browser window stays only when its address was read and is allowed. Listing the apps to include means a newly launched app is missing until the filter updates, never recorded by mistake. The filter updates when an app launches or quits and every 2 seconds, and `updateContentFilter` swaps it without restarting the stream. Recall's own process is always left out. When someone chooses to record Recall's own windows, `OwnWindows` adds back the one window that `OwnWindowReview` has just cleared, by window ID, so a menu, dialog or approval never comes with it. `recall visual check-exclusion` proves this on the real screen.
- **Privacy by check.** `CaptureGate` drops a frame when the window list no longer matches the filter (a new browser window, a browser title that changed, a new private window). `FrontWindowCheck` asks, when each frame is captured, what is in front: `ScreenPrivacy.reason` is the same rule the screen text pipeline uses. Nothing is ever blurred afterwards.
- **Change detection.** `LumaThumbnail` shrinks the brightness plane to 160 x 90 with vImage. `FrameKeeper` keeps a frame when at least 0.1% of blocks moved by more than 12 of 255 steps compared with the last *kept* frame, and at most `maxFramesPerSecond`.
- **Encoding.** `SegmentEncoder` drives AVAssetWriter with the HEVC codec and hands the MP4 pieces to a delegate instead of a file, so the plain video only ever exists in memory. Each segment is one `OpenSegment` per display. It closes after 5 minutes, when the display changes size, at quit and when the visual record is switched off. Pause throws it away.
- **Saving.** `SegmentSaver` encrypts the MP4 with `EncryptedFileStore` (kind `video`), then adds the `video_segments` row and one `frames` row per frame in one transaction. Each frame links to the moment that started at most 2 seconds after it (`MomentStore.rowID(atOrBefore:)`). If the rows fail, the file is deleted.
- **Reading.** `FrameReader` finds a frame with `VideoStore.frame(nearest:)`, decrypts its segment to a 0600 temporary file, extracts the exact frame with AVAssetImageGenerator and deletes the file. `recall frame --at <time> --out frame.png` is the CLI for it. It refuses a frame more than `RecallQueries.nearestFrameWindow` (10 minutes) away, like `/v1/frame`.
- **Deleting.** `FrameRecorder.discardBuffered()` throws away the open segments before a delete. `RecentDeleter` deletes overlapping segments whole, with their frames and files. `RetentionJob` deletes segments that ended before a cutoff with `database.video.deleteSegments(endedBefore:)`, and then their files. Only tests use `VideoRetention.purgeVideo(olderThan:)`.
- **Measuring.** `recall visual spike` runs `VisualSpike` into a throwaway folder with a throwaway key: live when Screen Recording is allowed, otherwise on `SyntheticScreen`. `OCRCostProbe` timed the OCR blur idea.

### Meaning search

Meaning search turns text into vectors, lists of numbers whose direction says what the text is about, and finds the saved vectors that point closest to the query's.

```
  moments, transcript_segments            RecallEmbeddings
           |                          +----------------------+
           v  rows without vectors    |  EmbeddingEngine     |
   EmbeddingIndexer (RecallKit) ----> |  potion-base-8M or   |
   a CaptureSource in the app         |  bge-small-en-v1.5   |
           |                          +----------------------+
           v  one vector per chunk
   moment_embeddings, transcript_embeddings   (schema version 4, inside recall.db)
           ^
           |  brute-force cosine            FTS5 bm25
   SearchService (RecallKit) --------------------------+
           |  reciprocal rank fusion                    |
           v                                            v
   recall search, the server, MCP              moments_fts, transcripts_fts
```

- **RecallEmbeddings** `EmbeddingEngine` is the protocol: `prepare()` loads the model, `embed(_:as:)` returns one vector of length 1 per text, so a dot product is the cosine similarity. `HashingEmbeddingEngine` is the fake every test uses, in the test-only `RecallTestSupport` target: it hashes words into slots, so texts that share words point the same way, and it needs no model.
- `EmbeddingModel` describes each real model: the Hugging Face repository, the exact commit and the SHA-256 of every file. `EmbeddingModel.forTier` picks one per hardware tier. `ModelFolder` downloads a model into a hidden folder, checks every file, then renames the folder into place, so a model folder that exists is complete. `HuggingFaceEmbeddingEngine` runs the model with the [swift-embeddings](https://github.com/jkrukowski/swift-embeddings) library on CoreML's `MLTensor`, on the CPU. `EmbeddingEngines` hands out the engine, or nil on macOS 14.
- `TextChunker` cuts long text into pieces of 1,200 characters that overlap by 200, at most 16 per row. `EmbeddingText` (RecallKit) adds the app and window title to the front of every moment chunk, so the window title helps a match too.
- **Schema version 4** adds `moment_embeddings` and `transcript_embeddings`: one row per chunk, with the model's name and the vector as 16-bit floats in a BLOB. `ON DELETE CASCADE` deletes the vectors with their row, so `RecentDeleter` leaves none behind. Two triggers delete a row's vectors when its text changes, so a moment that grew looks new to the indexer. `EmbeddingStore` (`RecallDatabase.embeddings`) is the only code that writes this SQL.
- `EmbeddingIndexer` asks for rows with no vectors from the current model, oldest change at least a minute ago, newest first, 16 at a time. It embeds them and saves the vectors only if the row still has the text it embedded. When nothing is waiting it sleeps 30 seconds. Between passes it keeps a watermark in memory, the highest moment rowid and transcript id below which every row is done, and only looks above it. **Schema version 5** adds `embedding_queue`, one number that triggers raise whenever a vector or a row is deleted or a transcript's text changes; when that number moves, the next pass checks the whole history once. It runs at background priority, waits on low battery (`BatteryCheck`), and keeps running while recording is paused, because it records nothing. When the model changes, it deletes the old model's vectors first.
- `SearchService.search(_:)` runs up to four searches: keyword (the FTS5 search) and meaning, over screen text and over transcripts. `MeaningSearch` compares the query vector with every stored vector that passes the filters, one at a time, and keeps each row's best chunk. `RankFusion` merges the ranked lists by position, not by score. `ResultLists` makes sure a row found by both searches appears once and puts rows with every word first. When a hybrid search finds no row with every word, `WordShare` raises the meaning matches that hold most of the words close together, and screens and speech take turns, starting with speech only when it is clearly closer. `Diversify` groups repeats and moves screens that show the same matching lines below other results. `SearchItemFormatter` prints the result.

### Menu bar controls

The app keeps its state in plain values, and AppKit only draws them:

```
 ScreenTextSource reports      control.json (observe)      lock, sleep, wake
            \                        |                        /
             v                       v                       v
                     AppController  (MenuState, no AppKit)
                                     |
           +-------------------------+--------------------------+
           v                         v                          v
   StatusIconModel            MenuModel.entries           AppStatusWriter
   (symbol + tooltip)         ([MenuEntry])               (app-status.json)
           |                         |
           v                         v
              StatusItemController (AppKit: NSStatusItem, NSMenu)
```

- `MenuState` holds the switches, the last screen text tick, whether the screen is locked, the moment count and the source lines. Its `phase` picks one answer in a fixed order: open failure, paused by you, locked, then the last tick.
- `MenuModel.entries(for:)` turns a state into menu lines (`MenuEntry`), and `StatusIconModel(state:)` picks the SF Symbol and the tooltip. Both are plain Swift, so `RecallAppTests` checks them without a window.
- `AppController` runs the switch changes (`ControlAction`) through `RecordingControl`. A timed pause is `pausedUntil` in `control.json`. Tests drive it with a temporary data folder and a made-up clock.
- `StatusItemController` rebuilds the `NSMenu` from `MenuModel` each time the menu opens, so it never shows stale items.
- `AppDelegate` connects them. Menu actions live in `AppDelegate+Actions.swift`, and sleep, wake and the lock screen in `AppDelegate+Session.swift`. `AppDelegate` opens the onboarding window at launch.
- `GlobalHotKeys` registers shortcuts with Carbon's `RegisterEventHotKey`. `HotKeyCombo` (RecallCore) reads `"ctrl+opt+cmd+R"` and knows the key codes, so `config.json` is checked in tests.
- `SessionWatcher` listens for sleep and wake (`NSWorkspace`) and for lock, screensaver and user switching. `AwayGate` (RecallKit) remembers why nobody is at the Mac, and `AwayAwareSource` wraps each recorder so it gets `isAway` while away, which stops it and saves what it holds. `control.json` is never touched for this, so unlocking cannot undo a pause you chose.
- Sleep stops every source and wake starts them again. Starts and stops queue behind each other (`queueLifecycle`), so a quick sleep and wake cannot run them out of order.
- A 5-second housekeeping timer ends timed pauses and runs `RetentionJob` when `RetentionSchedule` says it is due. Both compare clock times, so after a long sleep each runs once, not once per missed tick.
- `RetentionJob` (RecallKit) deletes audio segments and video segments, with their frames and files, that ended before the cutoff. A segment that started before the cutoff but ends after it stays. It also deletes screen text, transcripts and pins from before the text cutoff (`storage.textRetentionDays`, 90 days by default). Then `StorageBudget` applies the storage limit. `recall retention run` runs the same job. When it stops because the disk is full, `RetentionJob+FullDisk.swift` deletes the expired recordings in small steps, a file before its row if it has to, and runs the job once more. That second run leaves out the storage limit and keeps database copies from before an upgrade.
- `app-status.json` gained `pausedUntil`, `hotKeys` and `retention`, all optional.

### Server and MCP

RecallServer answers other programs: a REST API and an MCP server. It uses Apple's Network framework and about 400 lines of HTTP code of its own, in `HTTP/`, with no web library. Its only package dependency outside Recall is swift-embeddings, through RecallEmbeddings, because search can run the meaning model.

```
 curl, scripts                Claude Code / Claude Desktop
      |  HTTP + token               |  stdio (recall mcp)
      v                             v
 HTTPListener (127.0.0.1)       MCPStdio
      |                             |
 HTTPConnection -> HTTPRequestParser|
      |                             |
 Router -> RequestGuard             |
      |   (Host, Origin, token)     |
      |-- /v1/... ------------+     |
      `-- /mcp --> MCPServer -+-----+
                   MCPTools   |
                              v
                        RecallQueries  --> SearchProviding (ServiceSearch -> SearchService)
                              |        --> RecallDatabase (moments, transcripts)
                              `------> RecordingControl (POST /v1/control only)
```

- **Two ways in, one set of answers.** `RecallQueries` holds search, timeline, transcript, digest and control. REST query strings and MCP tool arguments both become a `QueryParameters` (a dictionary of strings), so both go through the same checks, limits and error messages. `MCPTools` turns typed JSON arguments into the strings REST would have received.
- **HTTP.** `HTTPListener` wraps an `NWListener` whose local endpoint is pinned to `127.0.0.1`. `HTTPConnection` reads one request, sends one response and closes, so there is no keep-alive to get wrong. A client gets 10 seconds to send its request, Recall gets 120 seconds to answer, and the client gets 120 seconds to read the reply; then the connection is dropped. `HTTPRequestParser` accepts only `Content-Length` bodies up to 64 KiB and headers up to 16 KiB, and rejects duplicate `Host`, `Authorization`, `Origin` and `Content-Length` headers.
- **Checks on every request.** `RequestGuard` runs before any endpoint. It refuses a `Host` other than `127.0.0.1:<port>` or `localhost:<port>` (DNS rebinding), any `Origin` not in `server.allowedOrigins` (web pages), and a missing or wrong token (401). It compares the token in constant time and reads the token file on each request, so `recall server rotate-token` applies at once. The search page's token is an HMAC of the current server token under a secret made each time the server starts, so rotating the server token or restarting the server ends it. It is accepted only on `GET`; any other method with it gets 403.
- **Token.** `ServerToken` keeps 32 random bytes as 64 hex characters in `<data folder>/server-token`, created 0600 under a hidden name and renamed into place.
- **Search seam.** `SearchProviding` is the one thing the server needs from search. `ServiceSearch` is the real one: it runs the same `SearchService` as `recall search` and turns the server's request and result types into RecallKit's. Its first supported mode is the default, so `mode` defaults to `hybrid`. Until the meaning model is on disk, it offers only `hybrid` and `keyword`, hybrid runs as keyword with a note, and `mode=meaning` is a 400. The app passes a `ServiceSearch` that shares the indexer's engine to `LocalServer(context:control:searcher:)`. `recall server run` and `recall mcp` use `ServiceSearch.installed`, which uses a model only if it is already downloaded. `KeywordSearch` is a keyword-only provider that only the server tests use; it lives in the test-only `RecallTestSupport` target.
- **MCP.** `MCPServer` is a small JSON-RPC 2.0 handler: `initialize`, `ping`, `tools/list`, `tools/call`, and notifications. `MCPStdio` reads one message per line from standard input and writes one reply per line. `POST /mcp` hands the body to the same `MCPServer` and answers with JSON (Streamable HTTP without server-sent events); a notification gets 202.
- **Who runs it.** `LocalServer` is the app's `CaptureSource`. It starts the HTTP server only when `server.enabled` is true and shows the port or the start error as its status line. `recall server run` starts the same `HTTPServer` in a terminal, and `recall mcp` runs `MCPStdio`. Both CLI commands open the database with `openExisting`, so they never create one.

### Search page

The search page is a few static files that the local server serves, and the JSON endpoints they call. There is no build step and no framework.

```
 recall ui / AppDelegate.openSearchPage()
      |  POST /v1/ui/ticket (token)        or HTTPServer.searchPageURL() in process
      v
 browser opens /ui/#ticket=T   (the part after # never reaches the server)
      |  GET /ui/, /ui/app.js ...  (no token, no data)
      |  POST /v1/ui/session {"ticket": T}  -> {"token": ...}, once, GET-only
      v
 app.js keeps the token in sessionStorage and sends it as Authorization: Bearer
      |-- /v1/search, /v1/apps, /v1/speakers, /v1/search/modes
      |-- /v1/frames  -> frame ids and times
      |-- /v1/frame   -> FrameReader decrypts the segment to a 0600 temp file,
      |                  reads one frame, answers a JPEG; the last file stays
      |                  up to 30 idle seconds, or until its segment is deleted
      `-- /v1/context -> the moment on screen then, and the speech around it
```

- **Files.** `Sources/RecallServer/SearchPage/` holds `index.html`, `style.css` and small ES modules: `api.js` (ticket trade, token, fetch), `dom.js` (builds elements, only ever with text), `filters.js`, `results.js`, `scrubber.js`, `transcript.js` and `app.js`, which wires them up. SwiftPM copies the folder into `Recall_RecallServer.bundle`.
- **Finding the files.** `SearchPageFiles` looks for that bundle next to the binary (`swift run`), in `../Resources` from the binary (Recall.app, where `scripts/build-app.sh` copies it), and next to the test bundle (`swift test`). It serves only plain names ending in `.html`, `.css` or `.js`, so no path reaches outside the folder.
- **Routes.** `SearchPageRoutes` answers `/`, `/ui` (both redirect to `/ui/`), the files, and the ticket trade. `Router` runs it before the JSON endpoints. `RequestGuard` still checks Host on every request and Origin on every request that has one; the only new allowed Origin is the server's own, `http://` plus the Host that passed.
- **Tickets.** `SearchPageTickets` keeps at most 20 unused tickets in memory, each 256 random bits, good once for two minutes.
- **Headers.** `HTTPResponse.securityHeaders` goes on every response, files and JSON alike: a strict Content-Security-Policy, `nosniff`, `no-referrer`, `no-store` and `Cross-Origin-Resource-Policy: same-origin`.
- **New queries.** `RecallQueries+Filters.swift` (apps, speakers, modes), `RecallQueries+Frames.swift` (frame list and one frame) and `RecallQueries+Context.swift`. They read through `MomentStore.appNames`, `TranscriptStore.speakerNames` (`FilterOptions.swift`) and `VideoStore.frame(id:)`. `RecallQueries` opens the media key lazily through `LazyMediaFiles`, only when a frame is asked for.

### Install and start at login

The scripts and app pieces that put Recall on a Mac and start it.

- `scripts/install.sh` copies a built Recall.app into `--prefix` (default `~/Applications`) and links `Contents/MacOS/recall` into `--bin-dir` (default `~/.local/bin`). It copies to `Recall.app.new` and swaps, so a failed copy leaves the old app in place.
- `scripts/uninstall.sh` quits the app, runs the bundled `recall login-item disable`, removes the app and the link, and deletes the data folder and Keychain keys only when asked. `RECALL_DATA_DIR` and `RECALL_KEYCHAIN_SERVICE` point it somewhere else, and `--dry-run` only prints. When it's asked to delete data, it stops before it changes anything if the folder isn't clearly Recall's own, if both usual folders may hold a history and none is named, or if another Recall is running. An empty `RECALL_DATA_DIR` or `HOME` always stops it. The rules are in `docs/decisions/2026-12-27-uninstall-deletes-only-what-recall-made.md`. A new file in the data folder needs its name in `is_recalls_own`.
- `scripts/lib/app-process.sh` finds, quits and opens the Recall.app at one exact path. It matches the process by its binary path and quits it by process ID through `NSRunningApplication.terminate`, so a Recall running from another folder is never touched.
- `LoginItem` (RecallKit) turns Start at login on and off through the `LoginItemService` protocol. `SystemLoginItemService` is the real one on `SMAppService.mainApp`; tests use a fake. Both the menu and `recall login-item` use it.
- `LoginItemMenuItem.make()` (RecallApp) builds the "Start at login" menu item with its checkmark.
- The onboarding window is five small files in RecallApp. `OnboardingStep` turns a `PermissionReport` into one row per permission. `OnboardingRecord` decides whether the window opens and saves what was skipped in `onboarding.json`. `OnboardingModel` checks the permissions once a second while the window is open. `OnboardingView` is the SwiftUI layout, and `OnboardingWindow` opens and closes it. `AppDelegate` calls `OnboardingWindow.shared(for:).showIfNeeded()` once at launch.
- The tests in `Tests/RecallAppTests/InstallScriptTests.swift` run both scripts with `/bin/bash` against a fake Recall.app in a temporary folder, with HOME, the data folder and a fake `security` command all inside it.

### Milestone 2: Review fixes, capture and privacy

DECISIONS.md has the why for each of these. Newer decisions are in `docs/decisions/`, one file each.

- **One change at a time.** `LiveSources.inOrder` runs every start, stop, switch change and discard after the one before, and a switch change reads `control.json` when its turn comes.
- **Away is not pause.** `RecordingState.isAway` (memory only) stops recorders and keeps what they hold. Only `paused` throws it away.
- **Timed pause.** `RecordingState.pausedUntil` is in `control.json`. Setting `paused` clears it, so `recall pause` and `POST /v1/control` cancel a timed pause.
- **Encoder safety.** `OpenSegment` cancels its encoder only after a running append or finish returns. `FrameRecorder.discardedUntil` drops frames captured before a delete. `VideoSegmentEncoder` lets tests use a fake encoder.
- **Stream restarts.** `FrameSource.start` takes an `onStop`. `DisplayStream` reports ScreenCaptureKit's stops, `ScreenCaptureFrameSource` reports display changes, and `FrameRecorder+Capture.swift` restarts with a backoff (`RestartTiming`).
- **Browser windows.** `BrowserWindowAddresses` reads the address of every browser window Accessibility lists, matched by place and size and then by title, and reports which ones it matched but could not read (`BrowserWindowReads`). `CaptureGate` checks the window list for every frame. `CoalescingRefresh` runs one filter refresh at a time.
- **System audio.** `SystemAudioInput` leaves out the apps `SystemAudioPrivacy` names, and drops all system audio when a privacy concern cannot be tied to playback. For supported apps with known audio processes, `PlaybackSilence` can limit silencing to playback intervals. With private windows excluded, apps in `neverBrowserBundleIDs` still need private-title checks even though Recall skips address checks. `AudioPrivacySurvey` in RecallScreen makes that call with the same window checks as the video. It returns an `AudioDoubt`, whose `reason` names the browser and the kind of doubt and goes into the status line. `HeldSystemAudio` keeps system audio in memory until a survey that started after it clears it, and drops it when a survey tightens the filter. `BrowserWindowEvents` (an `AXObserver` for new browser windows) marks the hold, so audio heard after a new window opened is dropped even when the next survey is clean. `SurveyDeadline` bounds the wait for each survey. A survey that fails or runs late drops the hold and says so in the status. `ScreenCaptureAudioSource` owns the `SCStream`, so tests use a fake source. Every time the hold compares is a `ContinuousClock.Instant`, which keeps counting through sleep and does not move when the wall clock is set: each `AudioSamples` carries `heardAt` for these checks beside `startedAt`, the wall time that goes into the database. Survey starts and ends, window events, Core Audio output intervals, the filter settle time and `StreamRecorder`'s "discarded until" all use the same clock. `SystemAudioInput` and `AudioRecorder` take a `now` closure, so tests move the steady clock and the wall clock apart. `docs/decisions/2026-12-12-audio-hold-on-a-steady-clock.md` says why.
- **Pause and transcription.** `ChunkQueue.dropWaiting` asks the handler, in turn, to drop its waiting work (`AudioChunkHandler.discardWaiting`). `AudioRecorder.removeSound` first deletes the sound of the last minute's clips without words, from what `RecentClips` and `ClipClaims` know in memory, so a busy database does not hold it up. `StreamWorker` then finds any others in the database, and `AudioSegmentSaver.deleteRows` removes the rows.
- **Embedding worker.** `ParentWatch` ends `recall index worker` when its parent exits. `EmbeddingIndexer.stop()` calls `EmbeddingEngine.stop()`, which ends the worker.
- **Model faults.** `EmbeddingIndexer` marks a failed row only once another row has embedded. Three failed rows in a row throw `EmbeddingIndexerFault`, mark nothing and restart the worker after a growing wait.
- **Busy saves.** `BusyRetry` in RecallStorage tries an insert again on SQLITE_BUSY or SQLITE_LOCKED. `SegmentSaver` and `AudioSegmentSaver` keep the encrypted file on those errors, and most files when a damaged page made the connection useless. After other errors they delete it.
- **Housekeeping.** `DatabaseFileWatch` notices a deleted `recall.db`. `EmbeddingIndexer` retries a failed model load.

## Details that used to be code comments

The code has no comments. These are the facts the comments held that names and tests do not show. DECISIONS.md has the reasons, under "Reasons that used to be code comments".

### Signing and the app bundle

- `scripts/build-app.sh` builds `build/Recall.app` with the menu bar app, the `recall` command and the SQLCipher framework they both load. The CLI sits next to the app binary, so both share one rpath and one signing setup. `cp -R` keeps the framework's internal symlinks (`Versions/Current` and the rest).
- macOS recognises a program by its code signature, not its path. The Accessibility switch and the Keychain item's access list both name the signature. With a certificate the signature is "this identifier, signed by this certificate", which survives rebuilds. With ad hoc signing it is a hash of the exact binary, so every rebuild looks like a new program: the Keychain asks for the password again and the Accessibility switch stops working.
- The app and the CLI get the same certificate and the same identifier, so the Keychain treats them as one program and neither one prompts when it reads a key the other made. See "Two programs, one Keychain item".
- The script uses the first "Apple Development" identity in the login keychain (Xcode makes one when you sign in with an Apple ID in Xcode, Settings, Accounts). `RECALL_SIGN_IDENTITY` picks another by SHA-1 hash, and `-` forces ad hoc signing. It reads the hash from `security find-identity`, and `codesign`'s own messages are replaced with fixed ones, because they can name the signer.
- Signing goes from the inside out: framework, then CLI, then the bundle, whose signature covers everything inside it. Extended attributes such as a quarantine flag make `codesign` fail, so the script clears them first. The app and the CLI both get `scripts/Recall.entitlements`, which claims `com.apple.security.device.audio-input`: the hardened runtime blocks the microphone without it, even when the Microphone switch is on.
- With a certificate the hardened runtime is on. It only loads libraries signed by the same team, which is why the SQLCipher framework is re-signed with our certificate. Ad hoc signatures have no team, so ad hoc builds leave it off.
- `scripts/install.sh` replaces the app in place. macOS ties the Accessibility, Screen Recording and Microphone switches and the Keychain access list to the bundle ID (`io.github.harsha0912.recall`) and the certificate, not the file, so a newer build signed with the same certificate keeps every grant. It copies next to the old app and then swaps, so a failed copy never leaves a half-installed app. Only the copy at the install path counts; a Recall running from `build/` is left alone.
- `scripts/lib/app-process.sh` finds, quits and opens the app by path and process ID, never by bundle ID. `ps` may show a path under `/var` as `/private/var`, so its pattern matches both. Quitting uses `NSRunningApplication.terminate`, like the Quit menu item, so the app finishes its files, and falls back to SIGTERM after 15 seconds. Opening passes `RECALL_DATA_DIR` and `RECALL_KEYCHAIN_SERVICE` on, because `open` does not hand the shell's environment to the app.
- `scripts/uninstall.sh` removes the login item before the app, because the bundled `recall` does that. It removes the `recall` link only when it points into the app it removed. Without `--delete-data` or `--keep-data` it asks in a terminal and keeps the data when nobody can answer. With `RECALL_DATA_DIR` alone, the keys still belong to `~/Recall` too, because the app uses one Keychain service for every data folder.

### Storage

- Media file layout: a header of `RCLM`, a version byte, the chunk size (4 bytes) and a 16-byte file ID, then chunks of nonce (12 bytes), ciphertext and tag (16 bytes). The last chunk may be shorter, and an empty file has one empty last chunk. A header chunk size above 16 MiB is refused, so a damaged header cannot make Recall allocate gigabytes. The writer reads one piece ahead so it knows which chunk to seal as the last.
- `forEachChunk` can throw after it has handed out some chunks (damaged, cut short, wrong key). Treat everything already handed out as untrusted then.
- A playback copy keeps the original extension, because AVFoundation needs a plain file of the right type. The playback folder is set back to 0700 on every use, because an older folder may be looser. The app uses `$TMPDIR/recall-playback`; tests give each store its own folder.
- `MediaFolder` refuses a stored path that is absolute or has a `..` part, so a damaged or hostile row can never make Recall read or delete a file outside `media/`. Day folders use local time.
- The media key is made under `ProcessLock.keyCreation` like the database key, and a missing key next to existing media files is an error (`keyMissingForExistingMedia`). A failed open of the lazy media store is not remembered, so the next call tries the Keychain again.
- SQLCipher does not check the key at `PRAGMA key`. A wrong key shows up as "file is not a database" on the first read, which Recall reports as `StorageError.wrongKey`.
- SQLite makes `-wal` and `-shm` with the main file's permissions, so `recall.db` is set to 0600 before the first write, and that makes all three 0600. An existing data folder is set back to 0700 on open.
- The connection lock also keeps "run a statement, then read `sqlite3_changes` or the last row ID" from mixing with another thread's statement. It is recursive so a transaction body can call store methods.
- `ProcessLock` blocks its thread while it waits, so never take one on the main thread. It retries after EINTR. The lock file is 0600 in a 0700 folder. The lock files beside the database are `recall.db-keys.lock` (making a key), `recall.db-schema.lock` (opening and migrating) and `recall.db-purge.lock` (scrubbing deleted text).
- Schema steps are append-only. Never edit an old step, because people have files made by it.
- SQLite treats a negative LIMIT as no limit, so the range queries bind -1 when there is none.
- `frame(nearest:)` runs one indexed lookup on each side of the time instead of sorting every frame. Meaning search filters run in SQL while vectors stream past one by one; for transcripts the time filter applies to the segment start.
- `purgeVideo` deletes rows in one transaction, then files. A file that cannot be removed has no row left, so nothing shows it and `MediaSweep` removes it later. If it counts as an earlier history's, as it can after a restore, it stays until its time limit. `deleteRecords` counts frames before and after, because they go by cascade.
- An empty `RECALL_KEYCHAIN_SERVICE` counts as unset, except in `scripts/uninstall.sh`, which stops before deleting data if no folder is set either. Deleting a Keychain key makes the data unreadable for good, so only uninstall does it, together with the data.

### Audio

- `AACFile` lets AudioToolbox seek within a memory buffer as it writes the M4A header. It reserves space for the clip’s actual duration and finishes the encoder and file before encryption. See [the audio decision](docs/decisions/2026-12-16-keep-recorded-audio-in-memory-until-encrypted.md).
- If the `audio_segments` row cannot be saved after the encrypted file is written, the saver deletes that file at once, unless it [waits for its row](#media-that-waits-for-its-row). Pause deletes files first, then their rows in one transaction, so a busy database cannot keep the audio. A failure is logged and tried again on the next change of state, and the catch-up skips those segments for the rest of the session.
- `MicrophoneInput` puts every `AVAudioEngine` change under one recursive lock: the engine is not thread-safe, and macOS can post a configuration change from inside `start()`. The tap takes 4,096-frame buffers, about one every 85 ms.
- When the default input is a Bluetooth headset and the Mac has a built-in microphone, `MicrophoneInput` records the built-in one (`MicrophoneDevice.builtInInsteadOfBluetooth`), so the headset stays in its music mode and its buttons keep controlling playback. It then watches the default input and starts again when that changes (`docs/decisions/2026-12-15-record-the-built-in-microphone-when-the-default-input-is-bluetooth.md`).
- `AudioResampler` feeds `AVAudioConverter` one buffer at a time and answers "no data now", not "end of stream", so the converter keeps its filter state and the joins are clean. That needs one converter per input format, used by one thread at a time, in order. The converter mixes channels with names, such as left and right. `AudioResampler` adds up numbered channels itself, because the converter turns those into silence (`docs/decisions/2026-12-23-add-up-numbered-microphone-inputs.md`). The converter holds back a few milliseconds, so output is a little short until the next buffer.
- A stream that stops and keeps its chunk first waits for the audio already received to reach the chunker, then saves. A discard cancels that wait. A session counter ignores late audio from an older start, and `discardedUntil` drops device buffers that started before a delete. A busy flag keeps a start and a stop from overlapping; a stream switched back on while stopping restarts.
- On quit the recorder gives the transcription queue at most 5 s (`quitWait`). What is not transcribed by then stays saved for the catch-up. The CLI and tests wait for everything.
- Pause drops queued chunks, and on-disk ones from the last minute, but keeps open stretches, so audio already transcribed still gets its offline speaker pass if that could change a name. A delete drops the stretches too. A failed offline relabel keeps the live names.
- The catch-up stops when the model or the database fails and starts again with the next live chunk. If the speech model could not be reached over the network, it also tries again by itself after 1, 2, 4, 8 and then every 10 minutes. Those tries stop with recording, for pause, lock, sleep or quit, and start over when it resumes. Other model failures wait for the next speech, because FluidAudio can delete and download the model again on each of those tries. Both streams share one timer (`ModelRetry`), and any speech that loads the model brings back the clips waiting in both. If recording has stopped by then, they wait until it resumes. Clips from the last minute wait for the next try, so what the other side of a call was saying is there to compare them with. The recorder turns the timer on and off without waiting for a worker, so pause is never held up. A segment whose file is missing or damaged, or that had sound but gave no text, is skipped for the session and tried again at the next launch.
- Parakeet refuses audio shorter than one second; Recall treats it as silence. The diarizer is skipped when the engine heard nothing. The status line counts pending clips up to 1,000.
- FluidAudio's `SpeakerManager` keeps voice fingerprints while the diarizer lives, which is how a voice keeps its ID across chunks. Each stream has its own live diarizer, so mic voices and call voices are never matched. The live diarizer is pyannote segmentation in 10 s windows plus WeSpeaker embeddings; the offline one adds VBx clustering. Loaders re-check "already loaded?" after a download, because an actor lets another call in meanwhile.
- Both streams leave unmatched speech unknown. The "Me" filter matches only stored labels. Ties break by ID so results are deterministic. Segments are cut short (0.6 s pause, sentence end, 15 s) because each gets one speaker.
- An excluded app's helper processes are left out with it when their parent app is excluded. The "excluded app runs with no window" check matches exact bundle IDs only, or a browser's windowless helpers would silence everything. The silence decision is asked at start, every 2 s and when an app launches; `recall audio record` asks the same survey.
- Audio code logs to `io.github.harsha0912.recall` and never logs samples or transcripts.

### Screen

- ScreenCaptureKit's survey includes windows on other Spaces, so a private window is left out before it is moved onto the screen. ScreenCaptureKit and Accessibility both give window frames in screen points from the top left of the main display, which is why they can be matched by place and size. Two windows at the same place are told apart by title. Window titles from `CGWindowList` need Screen Recording, which the visual record has.
- For the sound rule, a browser window may show a page when it has a title, or when it is on layer 0 to 3 (normal or floating, as picture in picture is) and at least 100 by 100 points (`ScreenWindow.mayShowAPage`). Untitled tooltips, menus and other helper windows are smaller or on a higher layer.
- When the address bar is the source, `https://` is added if `://` is missing, and text with a space is refused. `AXURL` and `AXDocument` return CFURL values. The Accessibility prompt key is written as the string `AXTrustedCheckOptionPrompt`, because Swift 6 refuses the global constant as unsafe to share.
- ScreenCaptureKit also sends idle and blank buffers; only `complete` ones are frames. Capture sizes are rounded down to even numbers for 420v and HEVC. Starting is all or nothing across displays. `SCContentFilter` and `ScreenFrame` cross actors as unchecked values; nothing writes to a buffer after it is handed out. Frames arrive in capture order, and none arrive after `stop()` returns.
- The frame stream into the recorder keeps only the newest 2 frames, so a slow save drops old frames instead of holding ScreenCaptureKit's buffers. Start and stop requests run in order. A start counter ignores a stop reported by an older start. The frame rate cap allows 10 ms of slack. `FrameKeeper` resets on every start, so each segment begins with a key frame.
- The encoder gives each sparse frame its own time, and a frame lasts until the next. AVAssetWriter hands over MP4 pieces every 60 s, joined at the end. `RECALL_VIDEO_SEGMENT_SECONDS` accepts 10 to 300. `recall frame --out` writes a 0600 PNG.
- The [steady trial](docs/decisions/2026-12-20-steady-video-storage.md) limits key frame intervals to 60 frames and 60 seconds. Adaptive capture keeps its 30-second limit. `FrameRecorder` [checks disk space](docs/decisions/2026-12-20-hold-video-on-low-space.md) before starting, every five seconds while watching the disk and on the serial save queue before writing each movie.
- The filter log line has counts only, never names or titles. A status line never includes captured text.

### Core rules

- Setting `paused` clears `pausedUntil`, so "pause for 15 minutes" writes `paused` first and `pausedUntil` second. A missing `callMode` or trial key in `control.json` counts as off. A missing `paused` or `visualRecordEnabled` is never guessed: see "What Recall does without an answer" in `docs/decisions/2026-12-22-keep-the-switches-when-the-file-has-no-answer.md`.
- `Redactor` is idempotent because no rule matches a mask; a new rule must keep that. The password rule skips a value starting with `[` because that is already a mask, which is one reason rule order matters. A rule masks only the group that holds the secret, so the context stays readable.
- The shortest `captureIntervalSeconds` is 0.5 s. A hot key ends in one letter or digit and includes Control, Option or Command; Shift alone is refused because Shift-R is a capital R. An empty string turns a shortcut off, and two equal shortcuts are an error. Key codes follow key position on the US layout, not the letter.
- `CaptureSource` methods can be called from different threads, so a source is an actor or locks its state.
- `Moment.Source.ocr` marks a moment whose text `OCRFallback` read from the visual record's frames. Every other screen moment is `accessibility`.

### App and command line

- A menu bar app is never the front app, so it activates itself before it shows the delete alerts and the onboarding window. The `NSStatusItem` is kept in a property, or macOS removes the icon. The "Start at login" item keeps its controller in `representedObject`, because a menu item holds its target weakly, and AppKit refreshes the checkmark each time the menu opens. A dash means macOS waits for approval.
- Carbon's hot key callback is a C function and cannot capture Swift values, so it finds one shared `GlobalHotKeys`. A shortcut another app owns is skipped and reported. If saving `control.json` fails after a menu click, the app shows an alert.
- `AwayGate` keeps a set of reasons, because the screensaver often starts and then the screen locks; ending the screensaver must not resume while locked. Only recorders are wrapped in `AwayAwareSource`; the server and the indexer keep running while locked.
- `LiveSources.start()` watches `control.json` before it starts the sources, so a change during startup is not missed. A discard request already in the file at launch counts as done. `discardBuffersRequestedAt` is rounded down to whole seconds, because `app-status.json` stores whole seconds, and is always at least one second after the last one.
- After a delete, `CapturePipeline` forgets the last moment and the unredacted snapshot it keeps for merging, and the source recounts moments. `RecentDeleter` also deletes rows stamped a little in the future.
- `QuietWatch` notices when screen text, pictures or the answers to its status requests stop while Recall should be recording, from its own dispatch queue. The menu shows it, and `app-status.json` carries it in `message`.
- `BrokenHistory` stops the recorders when a failed save, a small read and an empty write show that the database connection is of no use any more. See [the decision](docs/decisions/2026-12-24-stop-when-nothing-can-be-saved.md).
- `app-status.json` is not rewritten for a new capture time alone; the 30 s heartbeat carries it. Retention counts as due when the clock went backwards past the last run, and its `MediaSweep` uses the real clock.
- For Accessibility and Screen Recording macOS cannot tell "not asked" from "denied", so onboarding sends those to System Settings. Recording starts whether or not onboarding finishes. `onboarding.json` is 0600; a file that cannot be read shows the window again.
- Synchronous CLI commands wait with `RunLoopWait`, so the main run loop turns: `NSWorkspace` keeps the front app current and sleep and wake notices arrive. `recall capture` prints app and window names, never text. `recall server run` runs even with the server switched off; the port comes from `--port`, then `config.json`, then 3939. `recall audio record` and `recall capture` ask `CommandSwitches` for the saved pause, a pause the app couldn't save, the microphone switch, the screen lock and, for screen text, a sleeping display. A choice nobody has made counts as paused or microphone off there only if `app-status.json` exists, or if the switch file disappeared while the command ran, so a throwaway folder still records. `recall audio export` writes a plain copy you must delete.
- `recall transcribe --chunk-seconds` without `--save` uses a temporary database with an in-memory key and deletes it, so it touches neither your history nor the Keychain. A whole file is labelled by the offline diarizer; its start time is the file's creation date. A chunked run that had any failed chunk throws the last error, so errors do not look like silence.

### Meaning search

- The indexer and search must cut text the same way, because search rebuilds the chunks to pick the snippet. The snippet leaves out the "App | Window title" prefix.
- bge-small embeds a query with the prefix "Represent this sentence for searching relevant passages: "; potion has none. The stored model ID is `repository@<first 8 characters of the commit>`, so a new pinned revision re-embeds everything. bge-small pools from the first token; potion averages tokens.
- `TextChunker` ends a chunk at the last space in the second half of the window, and the overlap starts at a word start. A model file that fails its SHA-256 check is deleted at once. The test engine hashes with FNV-1a because Swift's `hashValue` changes every launch.
- `MeaningSearch` breaks equal scores by newer row first; `RankFusion` keeps first appearance. `BatteryCheck` reads a value macOS already keeps, so it costs nothing; `recall index run` never waits for it. The app's indexer and server share one engine.

### Server and search page

- `POST /v1/control` accepts only JSON booleans; `JSONSerialization` turns `true` and `1` into the same `NSNumber`, so the code checks the number's type. The digest endpoint checks the exact `YYYY-MM-DD` shape before it builds a path, which also stops `../`.
- Two `Host` or two `Content-Length` headers are refused, because they are a known way to make a server and a client disagree about a request. The Host check reads the port when a request arrives, because with port 0 the port is known only after start. The listener sets no Bonjour service. Its start continuation resumes once, because `NWListener` reports several states.
- The server keeps answering while recording is paused. `/v1/frame` returns the frame ID, display ID and capture time in response headers. Tickets are compared in constant time; with 20 waiting the oldest goes.
- Response headers: `nosniff` stops a browser running JSON as a script, `Cross-Origin-Resource-Policy: same-origin` stops other sites loading the bytes, `no-store` keeps history out of the disk cache, and `no-referrer` keeps the page address out of links.
- MCP JSON has no line breaks, because stdio is one message per line, and leaves slashes unescaped. `JSONValue` decodes integers before doubles, so an id of 1 comes back as 1. A failed tool call is a normal answer with `isError: true`, so the assistant can read it and retry. The server agrees to a protocol version it knows, or offers its newest.
- `GET /v1/context` defaults to one minute of speech either side, capped at 10 minutes, and uses the same 2 s frame-to-moment rule. A new `recall ui` link in the same tab changes only the part after `#`, so `app.js` reloads to trade the new ticket. The scrubber covers five minutes either side, never lets an older answer replace a newer one, and revokes blob URLs. It also asks `/v1/context` for the screen text at the opened time and shows it unless it matches the text beside the first frame. It asks one second early: result times are rounded down to the second, so the 2 s rule then ends inside the second the result was saved. `SearchPageFiles` reads a flat bundle and the `Contents/Resources` layout.

### Tests

- Blocking work in tests (a raw socket read, waiting on child processes, a busy-timeout insert) runs on a GCD thread, never in the test's task, because Swift concurrency shares a few threads across all tests and a small CI runner would starve.
- The Host and Origin tests send hand-written bytes, because `URLSession` always sets its own Host. The loopback test connects to the Mac's LAN address, which must fail, and to 127.0.0.1, which must work; it is skipped without a LAN address.
- Fake secrets in the redactor tests are joined from pieces at run time, so GitHub's secret scanner does not flag them.
- The race tests use real processes, because the hazards only exist across processes, and run one race at a time. `RECALL_TEST_KEY_PAUSE` makes each helper wait after finding no key, `RECALL_TEST_KEY_OVERWRITE=1` makes the file store overwrite like the old Keychain code, and a "go" file starts every copy at once. `FileKeyStore` adds with `link()`, which fails when the name exists, like `errSecDuplicateItem`. The helper does not depend on RecallKeychain and no product ships it.
- The search page demo prints its link on standard error, because `swift test` holds standard output until the test ends. It stops after `RECALL_UI_DEMO_SECONDS` (600 by default) and seeds one HTML injection moment.
- The fake embedding worker ends itself with SIGKILL, which `WorkerProcess` reports as a crash and macOS writes no crash report for.

## Media that waits for its row

`SegmentSaver` and `AudioSegmentSaver` write the media file first and insert its row after. When the insert stays busy through `BusyRetry`, or [nothing can be saved any more](docs/decisions/2026-12-24-keep-sound-and-video-when-nothing-can-be-saved.md), `PendingMediaRows.keep` writes the row, encrypted, to `.<id>.row` beside the file. `MediaSweep` skips a file that has a `.row` beside it, and a `.row` whose file still exists. Given a `LazyMediaFiles`, the sweep finishes any `DiscardedVideo` removals and then calls `PendingMediaRows.recover`, which inserts each intact file's row and logs a damaged or missing one in `media-lost.log`. It tries each one on a second connection first and takes that back, because a damaged page would make the app's own connection useless. That connection gets its key from the open one, so macOS isn't asked again. A file or note it cannot read yet is kept and counted as unread. `UnsavedMedia` holds a file lock on each new recording until its row or note is saved, and the sweep leaves a locked file alone however old it looks. `CaptureContext.live` and both retention callers pass a `LazyMediaFiles`. `StorageNotes` turns the waiting count, the loss log and the purge marker into `recall status` lines.

## Sleep, lock and login

Every change in system state goes through one place, `LifecycleCoordinator` in RecallKit. `EarlyStop` comes before it for a lock and for sleep: it refuses new sound, pictures and window text, except Recall's own windows at a lock, without the main thread, until the Mac is unlocked or awake again. The app's `SessionWatcher` turns macOS notices into `SystemEvent` values and hands them over: sleep and wake from IOKit (`IORegisterForSystemPower`), display sleep and wake and fast user switching from `NSWorkspace`, lock and unlock and the screensaver from the `com.apple.screenIsLocked` family of distributed notifications, and power source changes from `IOPSNotificationCreateRunLoopSource`. If IOKit refuses the registration, sleep and wake come from `NSWorkspace` instead, without the wait described below.

The coordinator keeps three facts: asleep or awake, whether sources should run, and the set of away reasons in `AwayGate` (screen locked, screensaver, another user, display asleep, awake without the display, simulated lock). What status calls "recording" comes from `LiveSources` after the start has actually run, not from the coordinator's intent: while a start or stop is still queued, status says "starting" or "stopping". A source whose own status line names a problem reads "not recording". It runs every start, stop and apply on `LiveSources` through one queue, in order. Tests drive it with a fake `SystemStateSource`, a fake session probe and a fake deadline, so every ordering below has a test that needs no real Mac state.

Rules it follows:

- Sleep stops every source and tells macOS it may sleep only when the stop finished, or after 20 seconds, whichever comes first. macOS waits up to about 30 seconds for that answer.
- Each source gets 10 seconds to stop. One that takes longer is left to finish on its own and listed as "still stopping" in status. The queue moves on, so wake still starts every other source, and later sleeps skip it instead of waiting again. When its stop finally returns it is started again if the others are running.
- Wake starts the sources again only if they were running before sleep. Before it starts them it asks Core Graphics whether the screen is locked, whether this user is on the console and whether the main display is asleep. A locked screen wins over wake: sources start with the away flag set and stay stopped until unlock. A wake with the display still asleep, or with a display state it cannot read, counts as away too ("awake without the display"), so a dark wake (Power Nap) starts nothing that records. The display waking, or a probe that reads it awake, ends that.
- Lock, another user taking the screen, and a lock or user switch found by a probe at wake or at the 5-second check all turn call mode off in `control.json` and say so in status. Unlock does not turn it back on.
- Display sleep stops screen text and video only. The microphone, system audio in call mode and the meaning index keep going while the display sleeps and the session is unlocked. Lock, screensaver, another user and a dark wake stop everything.
- A second sleep or a second wake in a row is ignored and reported as ignored.
- Every 5 seconds housekeeping probes the session. A probe that reads locked or another user stops capture at once. Only an unlock notice, or a probe that reads unlocked, clears a lock. A probe reads unlocked when the lock key is present and false and the user is on the console. It also reads unlocked when the key is absent and the user is on the console, but only once `LockCheck` has confirmed the key on this macOS build: Recall saw it present and true while a lock notice said locked. The confirmation and the build number it was learned on live in `lock-check.json` in the data folder. A different build, or a lock notice that arrives while the probe does not read locked, throws it away, and the check falls back to notices only. A probe that cannot tell never clears a lock. A wake creates no lock by itself: only a lock notice or a probe that reads locked does. An unlock notice that arrives while the probe still reads locked is held until the probe stops reading locked.
- A user's pause lives in `control.json` and is never touched by any transition.

The table lists each part and what happens to it on each transition now.

| Part | Sleep | Wake | Lock, screensaver, display sleep, other user | Unlock and the rest ending | Login |
| --- | --- | --- | --- | --- | --- |
| Screen text loop (`ScreenTextSource`) | Task cancelled by stop | New loop after the lock and display check. If the start fails, `LiveSources` tries again at 2, 4, 8 up to 60 seconds, never while paused, locked or asleep, and status says "not recording" until it works | Paused by the gate's state, and each tick also reads the gate directly, so a tick that races the lock saves nothing. Display sleep pauses it too | Resumes unless paused | Starts after the database opens |
| Visual record stream and encoder (`FrameRecorder`) | Stream stopped, open in-memory segment encoded, encrypted and saved before macOS sleeps | Stream started again; if it fails, it retries at 2, 4, 8 up to 60 seconds and status says "trying again in N s". Stays stopped on a dark wake | Stream stopped, open segment saved; frames already queued or captured after the lock are dropped and counted as `droppedWhileAway`. Display sleep stops it too | Stream started again | Same retry if the display is not ready |
| Audio inputs and held system audio (`AudioRecorder`) | Both inputs off, open chunk saved; system audio still held for its privacy check is dropped | Inputs on again with the existing retry and backoff, shown as "waiting to retry". Stay off on a dark wake | Lock, screensaver, other user: inputs off, open chunk saved, call mode turned off. Each input's samples pass the gate's audio check where they enter the recorder, before the chunker, so samples that arrive while away are never saved or transcribed, even if an input's stop hangs. System audio released from the hold after the lock is dropped the same way. Display sleep alone: both keep recording | Mic on; system audio stays off until call mode is turned on again | Same retry if the input fails to start |
| Transcription queue | Stop waits up to 5 seconds for the queue; clips it did not reach stay saved and show as pending in status | New queue; earlier pending clips stay pending | Keeps working through the queue | Nothing to do | Pending clips show in status |
| Embedding worker (`EmbeddingIndexer`) | Stopped with every source; worker process ends, model memory released | Started again | Lock, screensaver, other user: stopped by `AwayStoppingSource`; worker process ends, model memory released. Display sleep alone: keeps running | Started again | Starts with the other sources |
| Local server | Listener closed, including one still opening when the stop came | Listener opened again on the same port; if the port is taken, or a running listener fails, it retries at 2, 4, 8 up to 60 seconds and status says so | Keeps listening | Keeps listening | Same retry |
| Hot keys | Stay registered (Carbon keeps them across sleep) | Nothing to do | macOS delivers no keys while locked | Nothing to do | Registered at launch |
| Menu bar | Last state stays | Updated by the next status change | Shows "Paused while the screen is locked" | Back to recording | Shows "Starting" while the Keychain retry runs |
| Database connection and WAL | Stays open; every write already finished before stop returned | Same connection | Same connection | Same connection | Opened after the Keychain answers |
| `ProcessLock` files | Held only while opening or making keys, never across a transition | Nothing to do | Nothing to do | Nothing to do | Taken and let go while opening |
| Encrypted segment files | Written whole to a `.partial` file, synced to disk, then renamed | Next sweep removes any clip or segment of the last 7 days that is shorter than its row says and logs it as lost. Its row goes too, unless a full backup may hold a copy | Same as sleep | Nothing to do | Sweep at launch recovers rows that were never inserted, removes cut-short files the same way, removes old partials |
| Status (`app-status.json`, `recall status`) | Last transition, time, outcome and each subsystem's state, read from the sources; "Still stopping" names a source whose stop passed 10 seconds; "Lock check" says whether a missing lock key may count as unlocked | Same, plus a note if sleep had to go ahead before every source stopped | Away reasons and any call mode note | Same | Login item state and the app's path; Keychain retry note, cleared when the retry gives up |

Found and fixed in this pass:

- macOS was never asked to wait for the stop at sleep. The app reacted to `NSWorkspace.willSleepNotification` with a task that macOS did not wait for, so a segment could still be encoding as the Mac went to sleep.
- Wake started every source without checking whether the screen was locked. If the unlock notice came later, capture ran on the lock screen until the lock notice, and if the lock notice came before sleep nothing changed, but if it was missed capture ran.
- A frame already queued in the stream or a screen text tick already running when the lock arrived could still be saved.
- Call mode stayed on across a lock.
- The embedding worker kept its model in memory while the screen was locked.
- A server port taken at wake left the server off until the next restart.
- When the wall clock jumped back, the frame keeper refused every frame until the clock passed the old time again, and an open segment refused frames stamped before its start.
- At login, a Keychain that was not unlocked yet failed the start for good. It now retries 8 times over about 2.5 minutes, only for "the Keychain is locked or not ready" errors (-25308, -25291, -25294; never -25293, which is what Deny returns). Every try after the first reads with interaction turned off, so a retry cannot raise a dialog.
- Encrypted files were renamed into place without being synced, so a power loss during sleep could leave a renamed file with missing data and a row pointing at it.

Clocks: waits between retries and the screen text loop use `Task.sleep`, which measures with the continuous clock, so a wait that spans sleep ends once at wake rather than firing many times. The 5-second housekeeping `Timer` and the 0.5-second `control.json` watcher are coalescing timers and also fire once after wake. Timed pauses end at a wall-clock time on purpose: "pause for an hour" at 2 pm ends at 3 pm even if the Mac slept in between. The retention schedule treats a clock that went backwards as due. Held system audio, its surveys and the audio delete cutoff are ordered on the continuous clock, so a wall clock set forward or back neither releases audio early nor drops it for an hour (`docs/decisions/2026-12-12-audio-hold-on-a-steady-clock.md`). Chunk and segment times are still wall-clock times, because they are what search and the timeline show. The video delete cutoff, `FrameRecorder.discardedUntil`, still compares wall-clock times.

Test hooks: with `RECALL_TEST_HOOKS=1`, a data folder that is not `~/Recall` and a `RECALL_KEYCHAIN_SERVICE` that is not the default, `recall debug simulate <transition>` writes a `simulation` request into `control.json`, the same file `recall pause` and `recall call-mode` write. The app reads it on its next poll, checks the same three conditions itself, runs the transition through the coordinator as `simulated`, waits until the sources have followed, and writes the answer to `app-status.json`. A simulated lock uses its own away reason, so a real unlock or a probe that sees an unlocked screen does not end it. A request already in `control.json` when the app starts is not replayed. `recall debug rows --from --to` counts moments, frames and audio clips stamped inside a time range, for the check that nothing was saved while locked.

## Shared text, quiet audio and the storage budget

A moment's text lives in `text_blocks`, one row per distinct block, and `moment_blocks` lists each moment's blocks in order. `TextBlocks.split` cuts at line ends chosen by content, so near-duplicate moments share most blocks. `moments.text` is empty for moments saved since migration 5 and still holds the text of older moments; `Schema.momentText` (`moments.text || joined blocks`) is the one expression every reader uses, and the view `moment_texts` is the content table of `moments_fts`.

Write path: `MomentStore.insert` inserts the moment row, then its blocks (looked up by FNV-1a hash and compared by text), then the FTS row, in one savepoint, or a `BEGIN IMMEDIATE` transaction when none is open. `update` stages the new block list at negative positions, drops the old positions, renumbers, and drops the moment's vectors when its text changed.

Delete path: `BEFORE DELETE ON moments` removes the FTS row while the blocks still exist. The cascade removes `moment_blocks` and `moment_embeddings` rows, and the triggers `text_blocks_release` and `embedding_vectors_release` delete a block or a shared vector once nothing points at it.

Meaning index: `EmbeddingIndexer.momentPlan` chunks a moment with `TextBlocks`, keys each chunk by SHA-256 of model and text, embeds only keys not yet in `embedding_vectors`, and saves rows that point at shared vectors. Transcripts keep their own vectors.

Audio: `AudioChunker` holds a 1 second pre-roll while nobody speaks and opens a chunk on the first speech frame. A chunk closes after 3 seconds without speech. `StreamRecorder.save` asks the `SpeechCheck` (Silero VAD through FluidAudio in the app and `recall audio record`) before writing; "no speech" drops the chunk, an unknown answer keeps it, and a pause or delete during the check drops it. The check waits at most 5 seconds for its model and answers "unknown" until it has loaded, so a stalled download holds sound in memory for no more than about 5 seconds.

Disk use: `RecallDatabase.databaseBytes` splits used database pages into vectors (`dbstat` over the vector tables) and text. `MediaFolder.bytes(of:)` adds up files. `StorageUsage` turns these and the rows of the last 3 days into the `recall status` lines. `RetentionJob` runs `StorageBudget` after the age rules: oldest video, then oldest audio, then, only when `storage.deleteOldTextWhenFull` is true, oldest text through `deleteRecords`. Without a budget setting, `RetentionPolicy.limit` also fits the budget to the free disk. When space is low, the budget is what Recall uses, less what it recorded since the last cleanup, worked out from the same measurement that decides what to delete, and only recordings that fit in that amount go. The app remembers that cleanup's time and size in `RetentionSchedule.mark`, in memory only, so the first cleanup after a start deletes no recordings or text for lack of space.

## Held frames and the Accessibility title

The visual record's frame path has one more step since the private window fix (DECISIONS.md, "Private browser windows are judged by their Accessibility title").

```
 DisplayStream frame
        |
        v
 CaptureGate (window list now vs the plan)  -- refuses --> asks for a survey
        |
        v
 HeldFrames / FrameHold (a copy, waits in memory)
        |   released by a survey that started after the frame was captured
        |   dropped by a survey that leaves out a new window, a window event,
        |   a failed filter update, stop, or the 10 s / 256 MB cap
        v
 FrameRecorder (front window check, FrameKeeper, OpenSegment)
```

- `ScreenCaptureFrameSource.refreshOnce()` stamps the time before it asks ScreenCaptureKit for the windows, builds the plan, applies a changed filter to every display, and only then tells `HeldFrames` what the survey found: when it started, when the filter was applied, and whether the new plan leaves out a window the old one did not (`CaptureFilterPlan.tightens(from:)`). The frames it releases go to `FrameRecorder` in capture order.
- `BrowserWindowEvents` runs once for the video too. A window-created event or a browser launch marks the held frames from 1 second before it and asks for a survey.
- `CaptureFilterPlan.make` takes `BrowserWindowReads`, not a list of addresses. `BrowserVideoRead` decides each browser window: cleared, or left out with an `AudioDoubt` for the status. `CaptureFilterPlan.videoDoubts` holds the on-screen ones, and `leftOutNote` turns them into the visual record's status text through `FrameSource.leftOutNote()`.
- `BrowserWindowReads.accessibilityTitles` carries the Accessibility title of each matched window, and `titlePrivacy(of:exclusions:)` says private, not private or unknown. `BrowserWindowAddresses.titleMatches` pairs an Accessibility title with a window list title.

## Text from the visual record's frames (OCR)

Some windows give Accessibility little or nothing to read: games, remote desktops, canvas apps, pictures of text. For those, the screen text recorder reads the text out of a frame the visual record already released, with Vision on the Mac. There is no new capture, no screenshot call and no new permission. The decision is in `docs/decisions/2026-12-12-ocr-fallback-from-recorded-frames.md`.

```
 FrameFlow.arrived (RecallScreen)
   CaptureGate allows the frame -> stamp the filter, the front window (CGWindowList)
                                   and the display's frame on it -> HeldFrames
        |   released by a survey
        v
 FrameRecorder.handle
   away, or FrontWindowCheck blocks it -> RecentFrames.forget(display)
   allowed and appended to video       -> RecentFrames.keep(frame)
   stop, pause, away, text only, delete -> RecentFrames.forgetAll()

 CapturePipeline.captureOnce (RecallKit), every 2 s
   AccessibilityReader snapshot (now with the window's process ID and frame)
   ScreenPrivacy.reason refuses it -> OCRFallback.leaveWindow(), stop
   visual record off or paused     -> OCRFallback.reset()
   OCRFallback.text(for: snapshot)
     fewer than 20 letters of Accessibility text?
     a kept frame of the same window (window ID, process ID, place, title), newer than
     the tick before this window came to the front and newer than the last one read?
     5 s since this window was last read? no read running?
       -> job on a serial utility queue: crop the window from the brightness plane,
          compare a 160 x 90 fingerprint with the last one, Vision only if it changed
     the text counts once the job finished and the same window is still in front
   -> ChangeDetector -> MomentMerge -> Redactor -> moments (source = 'ocr')
```

- A frame is kept only when it carries the stamps `FrameFlow` adds when the hold takes it, so a frame that skipped the hold never reaches OCR. It is kept only when its filter shows the front window and `FrontWindowCheck` allowed it, the same check that keeps a blocked site out of the video. `RecentFrames` holds a reference to one frame per display, not a copy. A frame refused on arrival because the Mac is locked or asleep doesn't clear it, that happens once the main thread handles the lock or sleep.
- The text path then runs its own check on the window in front: `ScreenPrivacy.reason` with the excluded apps, blocked sites, a browser without a readable address, private windows (unless `recordsPrivateWindows` is on) and Tor Browser. A refused window cancels any read and is never looked up.
- The front window at the frame's arrival and at its release must be the same (`FrontWindowStamp`). Before scheduling, reading or returning OCR text, Recall matches the Accessibility window to the front window in the current on-screen list by process, title and bounds. If another window in that process has the same bounds within two points, Recall skips OCR. The window ID must match the released frame and the OCR cache entry.
- `OCRFallback` calls `pixels.latestPictureTime` on the 2-second tick, which only takes a lock. The crop, the fingerprint and Vision run on `OCRFallback.queue`, a serial dispatch queue at utility priority, never on the main thread or a Swift concurrency thread. A window change cancels the job and the Vision request, and a result that finishes after the change is dropped.
- The text is used from the next tick on, so an OCR moment comes about 2 to 6 seconds after the window came to the front: the frame waits in the hold for a survey, and the result waits for a tick. The first tick usually saves the window title as an `accessibility` moment.
- `ScreenTextSource` resets `OCRFallback` (cancels the job, forgets the text it holds in memory) when the recorder is paused, away, stopped, switched to text only, or asked to delete recent history. If the Mac locks or goes to sleep during a read, that read leaves the window: the job is cancelled, and text from before then isn't used again until a newer picture confirms it. Its status detail line reads `OCR: N reads, M moments saved`, or why there were none.
- Without a visual record in `config.json` the app builds no `RecentFrames`, so there is no OCR at all and the status says so.

## Database upgrades

`RecallDatabase.connect` holds the schema lock, reads `user_version` and, for an existing file below the latest version, hands it to `DatabaseUpgrade`. That opens the file in exclusive locking mode (which fails while any other process has it open), checkpoints, copies it to `recall.db-backup-*`, and runs the migrations with a progress callback. The app passes a callback that sets `MenuState.upgrade`; CLI commands print progress to standard error; `recall status` reads `recall.db-upgrading.json` while the lock is held. `RetentionJob` removes backups older than `DatabaseUpgrade.backupDays`.

`StorageBudget.plan` decides the budget step from current sizes, deletable media (ended over 24 hours ago, audio only once transcribed) and, when allowed, older text. `enforce` carries it out, `dryRun` reports it, and `recall status` prints `BudgetPlan.statusLine`.

## Where the live wiring lives

`Sources/RecallKit/LiveCapture.swift` is split into two files, each named after what it holds:

- `CapturePipeline+Live.swift`: `CapturePipeline.live`, which builds the text pipeline (Accessibility reader, moments store, exclusions, OCR fallback when a visual record is kept) and its private `openMoments` helper.
- `CaptureContext+Live.swift`: `CaptureContext.live`, which opens the database with the Keychain key store, builds `LazyMediaFiles` and starts the background `MediaSweep`.

The protocols for what `LiveSources` runs are described in "Status lines and lifecycle" below.

## Status lines and lifecycle

`LiveSources` takes one ordered list and uses two protocols from RecallCore:

- `StatusSource`: `name`, `statusLine()` and `statusDetails()` (defaults to none). Anything with a line in the menu, `app-status.json` and `recall status` follows it. `TranscriptionStatusSource` follows only this one, so it no longer has empty `start`, `stop` and `apply`.
- `CaptureSource`: a `StatusSource` that is also started at launch, handed the switches with `apply`, stopped at quit and asked to `discardBuffered()`. The recorders, `LocalServer`, `EmbeddingIndexer` and the `AwayAwareSource` and `AwayStoppingSource` wrappers follow it. The name is kept, although the server and the indexer capture nothing.

`LiveSources(sources:)` keeps the whole list for `statusLines()`, so the lines stay in the order given, and keeps the `CaptureSource` entries as `sources` for start, apply, discard and stop. The app wraps only `CaptureSource` entries in `AwayAwareSource`.
