# Decisions

This file is the archive of decisions written before 2026-12-12, when the project moved to one file per decision. New decisions go in [`docs/decisions/`](docs/decisions/); that folder's README says how. Read this file for the history, but do not add to it.

The entries are roughly in the order they were written, but not strictly: some were inserted in the middle. Search by heading or date. When a decision changed, a later entry names the earlier one.

## 2026-11-28: Build fresh in Swift instead of forking Screenpipe

Every feature Recall needs is a native macOS API: accessibility text, screen capture, audio capture, the Keychain. Swift calls those directly. Screenpipe is a large Rust and Tauri codebase, and a beginner would spend her first months learning the build system instead of the product. We borrow ideas from Screenpipe but copy no code. The one exception would be code from an MIT-licensed tag, copied with attribution, and so far we have not needed any.

## 2026-11-28: Screenpipe's license is no longer MIT

Checked with the GitHub API on 2026-11-28 and re-checked while writing this entry.

- The current [LICENSE.md](https://github.com/screenpipe/screenpipe/blob/main/LICENSE.md) is the "Screenpipe Commercial License" from Negentropy Labs, Inc. It is free for personal, non-commercial use. Commercial use needs a paid Enterprise plan. GitHub reports the license as `NOASSERTION`.
- The switch from MIT happened in commit [81e412ff](https://github.com/screenpipe/screenpipe/commit/81e412ff5315dd7f6e270bed1911fadb2de5dc44) on 2026-06-10 ("license: move core from MIT to Screenpipe Commercial License"). Commit f390fa9d29 followed two minutes later ("single Screenpipe Commercial License for the whole repo").
- The last tag that is still MIT is [`app-v2.5.27`](https://github.com/screenpipe/screenpipe/tree/app-v2.5.27) (commit 54ecdf8d77, 2026-06-09). Its [LICENSE.md](https://github.com/screenpipe/screenpipe/blob/app-v2.5.27/LICENSE.md) is MIT. The next tag, `app-v2.5.31` (2026-06-11), already has the commercial license.
- Caveat: since commit 9a837543df (2026-03-05) the `ee/` folder has its own proprietary Enterprise license. So even at `app-v2.5.27`, only code outside `ee/` is MIT.
- The older plain `v*` tags stop at v2.3.27 (2026-04-06), which is MIT.

Nothing changes for us. We still build fresh and copy no code. If we ever want a snippet, it has to come from outside `ee/` at `app-v2.5.27` or earlier, with attribution.

## 2026-11-28: Two hardware tiers behind one transcription protocol

There is one `TranscriptionEngine` protocol and one setting, `auto`, `light` or `heavy`. The light tier must transcribe in real time on an 8 GB M2 MacBook Air, because that is kanjali17's laptop. The heavy tier targets a 64 GB M5 Max and can use bigger, more accurate models. `auto` picks light under 16 GB of memory and heavy otherwise. We only use open-source models, so nobody needs an account or a paid plan.

## 2026-11-28: SQLCipher with FTS5 inside it, key in the Keychain

The database is SQLCipher, which is SQLite with every page encrypted. The FTS5 full-text index lives inside the same encrypted file, so the search index cannot leak text either. If sqlite-vec works with SQLCipher, the vector index for semantic search goes in the same file later. The key is 256 random bits stored in the macOS Keychain, so there is no password to remember or lose. Audio clips and keyframe images will be separate files, each encrypted with CryptoKit.

## 2026-11-28: No diarization model behind a Hugging Face login

Speaker labels must work without a Hugging Face account or a gated download. That rules out pyannote's gated models. We will compare sherpa-onnx and FluidAudio.

## 2026-11-28: Score speech accuracy on a public dataset

Word error rate (WER) is measured on an excerpt of the AMI meeting corpus, which comes with human-written reference transcripts. Anyone can rerun the numbers. A recording of Harsha's own meetings comes later as a sanity check, not as the main score.

## 2026-11-28: CI on GitHub's free macOS runners, no model downloads

The repo is public, so GitHub's macOS runners cost nothing. CI never downloads multi-gigabyte speech models. Tests that need a model belong in the benchmark scripts, which people run by hand.

## 2026-11-28: Module layout

One SwiftPM package with these modules:

- **RecallCore** has plain models and rules with no OS or database code. It tests fast and is the easiest place for a beginner to start.
- **RecallStorage** owns the encrypted database and the key. Only this module knows SQL.
- **RecallScreen** owns everything that talks to the accessibility API. It is the one part that needs macOS permissions, so it sits behind a protocol that tests can fake.
- **RecallAudio** and **RecallServer** are milestone 2 stubs. They exist now so the layout does not have to change later.
- **RecallKit** wires the others together. The app and the CLI both use it, so the capture order lives in one place.
- **RecallApp** (the menu bar app) and **RecallCLI** (the `recall` command) are thin programs on top of RecallKit.

The split follows what each piece depends on. Code that needs a permission or a C library stays out of RecallCore, so most tests run anywhere with no setup.

## 2026-11-28: Lint with swift-format

`swift format` ships inside the Swift 6 toolchain that comes with Xcode. Nobody has to install anything, and CI uses the same tool. We run it with `--strict` so warnings fail the build too.

## 2026-11-28: Four-space indentation and 100-character lines

swift-format defaults to two spaces. Xcode defaults to four. We picked four so that Xcode's own re-indent (Ctrl-I) agrees with the linter and a beginner does not fight her editor. Lines can be 100 characters, which fits side-by-side diffs on a laptop screen.

## 2026-11-28: Swift Testing instead of XCTest

Swift Testing ships with Xcode 16 and newer, runs under `swift test` locally and on the `macos-26` CI runner, and needs less boilerplate. A test is a function marked `@Test` that uses `#expect`. There is no class to subclass and no `XCTAssertEqual` family to learn.

## 2026-11-28: CI runs on `macos-26` with its default Xcode

On 2026-11-28 the `macos-26` image ships Xcode 26.6 by default, and Xcode 26 includes Swift 6 and `swift format`. We use whatever Xcode the image picks instead of pinning one, so we do not have to update the workflow each time GitHub removes an old Xcode. The workflow prints the tool versions at the start of every run in case a lint result ever differs from a local run.

## 2026-11-28: No build cache in CI yet

The only dependency is swift-argument-parser, and the first CI run took 58 seconds from checkout to passing tests. A `.build` cache has to be keyed on the Xcode version, or a runner image update can restore modules built by an older compiler. That is more workflow than the time saved is worth today. We will add a cache when SQLCipher makes clean builds slow.

## 2026-11-28: Commit Package.resolved

Recall ships programs, not a library other packages import. Committing `Package.resolved` pins the exact dependency versions, so CI, Harsha's Mac and kanjali17's Mac all build the same code.

## 2026-11-28: macOS 14 is the minimum

macOS 14 (Sonoma) runs on every Apple Silicon Mac and has the APIs we need. Requiring macOS 15 would only buy small conveniences.

## 2026-11-28: URLs are stored as strings

`Moment.url` and `ScreenSnapshot.url` are `String?`, not `URL?`. The value goes straight into the search index and is shown back to the user. We never fetch it. A string also keeps odd browser addresses, such as `about:blank`, exactly as the browser reported them.

## 2026-11-28: Exclusion rules work on plain values

`ExclusionList.shouldExclude` takes a bundle ID, a window title and a URL string instead of a `ScreenSnapshot`. That keeps it in RecallCore with no dependency on RecallScreen, and tests can call it with three strings. A blocked host also blocks its subdomains, because `www.bank.com` and `login.bank.com` are the same bank. Private window detection matches title words such as "Incognito" and "Private Browsing", ignoring case. It misses browsers that leave those words out of the title, which the README lists as a known limit.

## 2026-11-28: Capture every two seconds by default

The change detector skips snapshots whose text has not changed, so a short interval costs almost nothing while the screen is still. Two seconds is fast enough to catch a message that is only on screen briefly. The benchmark will tell us whether the 8 GB Air needs a longer default.

## 2026-11-28: The server only listens on 127.0.0.1

`RecallServer.bindAddress` is the loopback address. Your screen history is private, so the local API must not be reachable from other machines on the same Wi-Fi.

## 2026-11-28: The menu bar app hides its Dock icon in code for now

`RecallApp` calls `setActivationPolicy(.accessory)`, which has the same effect as `LSUIElement` in an Info.plist. This works while the app runs as a bare executable from `swift run`. Once `scripts/build-app.sh` packages `Recall.app`, its Info.plist should set `LSUIElement` too, so the Dock icon never flashes at launch. Update: `scripts/build-app.sh` now sets `LSUIElement` in the Info.plist. The code call stays so `swift run RecallApp` also has no Dock icon.

## 2026-11-28: SQLCipher comes from the official SQLCipher.swift package

We use [sqlcipher/SQLCipher.swift](https://github.com/sqlcipher/SQLCipher.swift) 4.20.0, from Zetetic, the company that makes SQLCipher. It is a binary package: SwiftPM downloads a prebuilt `SQLCipher.xcframework` (about 50 MB, all Apple platforms) from the GitHub release and checks its checksum. Nobody runs `brew install sqlcipher`, and a clean CI runner builds it with no extra steps. The macOS slice reports `ENABLE_FTS5` and `HAS_CODEC` in its compile options, so full-text search works inside the encrypted file.

We looked at two other routes. GRDB with SQLCipher needs a custom build of GRDB, and GRDB is a large library a beginner would have to learn on top of SQL. Vendoring the SQLCipher amalgamation as a C target means generating and committing a 9 MB C file and compiling it on every clean build. The binary package was the least code to own.

The cost: the framework is a dynamic library. `swift build` and `swift test` handle it on their own, but `scripts/build-app.sh` must copy `SQLCipher.framework` into `Recall.app/Contents/Frameworks` and sign it, and the `recall` CLI needs to find it at run time too (an rpath to the app's Frameworks folder, or a copy next to the binary).

## 2026-11-28: Our own small SQLite wrapper instead of an ORM

`Database` and `Statement` are about 200 lines that call the SQLCipher C functions directly. Every query is plain SQL in `MomentStore`, so a beginner reads SQL she can paste into a SQLite shell instead of learning an ORM's query builder. We only have one table, so an ORM would add more to learn than it saves.

## 2026-11-28: The database key is a raw key, not a passphrase

The key is 32 random bytes from the Keychain, passed as `PRAGMA key = "x'...'"`. With a passphrase, SQLCipher would run 256,000 rounds of PBKDF2 on every open to slow down guessing. A random 256-bit key cannot be guessed, so that step only costs time.

## 2026-11-28: External-content FTS5 table with triggers

The FTS5 index points at the `moments` table instead of storing the text twice, which keeps the file smaller. Triggers update the index on every insert, update and delete, so no Swift code can forget to. Deleting moments with `deleteMoments(since:)` also removes them from search.

## 2026-11-28: Search quotes every word the user types

FTS5 treats `"`, `*`, `-`, `:`, parentheses, `AND`, `OR`, `NOT` and `NEAR` as syntax. `SearchQuery` keeps only letters, digits and `_` from each word and wraps it in double quotes, so `C++ (draft)` becomes `"C" "draft"` and never causes a syntax error. A trailing `*` survives, so `meet*` still finds "meeting". The cost is that power users cannot write FTS5 syntax themselves. We can add an "advanced" flag later if anyone asks.

## 2026-11-28: Redaction rules are a list of small named values

Each rule is a `RedactionRule` with a name, a mask label, a regex and an optional check. A beginner adds a rule by copying one `static let`. Rules run in order, biggest first: a whole private key block is masked before the API key rules run, so they cannot mask half a key and leave the rest. Card numbers must pass the Luhn checksum, so most order numbers and timestamps survive, but about one random 16-digit number in ten passes Luhn and will be masked. `key = value` lines are masked only when the value is at least 20 characters, mixes letters and digits, and has an entropy of at least 3.5 bits per character. A truncated private key with no END line is masked to the end of the text, because masking too much is safer than leaving key material.

## 2026-11-28: The Keychain test runs locally and is skipped in CI

`KeychainKeyStoreTests` uses a throwaway service name and deletes its item afterwards. It is skipped when the `CI` environment variable is set, which GitHub Actions always sets, because the runner has no unlocked login keychain to rely on. Every other storage test uses `InMemoryKeyStore` and a temp file, so it runs everywhere.

## 2026-11-28: Screen text comes from the accessibility tree, walked behind a protocol

`AccessibilityReader` reads the focused window's accessibility tree. The walk lives in `TextWalker` and works on an `AccessibilityNode` protocol, not on `AXUIElement` directly. CI has no Accessibility permission and no open windows, so a fake tree is the only way to test that password fields are skipped and that the limits hold. The real wrapper, `AXElementNode`, stays a thin layer of attribute reads.

## 2026-11-28: The walker collects a short list of roles

We keep the value of text elements (`AXStaticText`, `AXTextField`, `AXTextArea`, `AXComboBox`), the title of headings and links, and the description of images. Button titles such as "Close" and "Minimize" show up in every window and would drown out search results, so we skip them. Repeated strings count once.

## 2026-11-28: Password fields are skipped by role and subrole, before any read

A node whose role or subrole is `AXSecureTextField` is skipped along with its children. The walker checks this before it asks for the value, and a test uses a fake node that records reads to prove the value is never touched. Password fields return dots on macOS anyway, but we do not rely on that.

## 2026-11-28: Caps on every walk

`TextWalkLimits.standard` stops at 60 levels deep, 4,000 elements, 50,000 characters or 500 ms, whichever comes first. Each question to another app also has a 0.25 second timeout instead of the six-second default. A huge window or a frozen app then costs at most half a second per snapshot, not a stalled capture loop. On this Mac a busy Chrome page with 276 lines of text took 0.14 seconds. The numbers are starting points. The benchmark on the 8 GB Air may tighten them.

## 2026-11-28: The reader checks exclusions before reading text

The pipeline in RecallKit runs the exclusion check too, but `AccessibilityReader` also checks the app and the window title before it walks the tree. That way a password manager's window or a private browser window is never read into memory at all. The URL check still happens in the pipeline, since we need to read the URL first.

## 2026-11-28: Browser URLs come from Accessibility, not AppleScript

AppleScript would need a separate Automation permission per browser and does not work with Firefox. Accessibility already has what we need. We try the window's `AXDocument`, then the `AXURL` of the first `AXWebArea`, then the address bar's text, and keep only `http` and `https` addresses. URLs are read only for apps on a known browser list, because Electron apps such as Slack also contain web areas whose addresses mean nothing to the user.

Verified on this Mac (2026-11-28): Google Chrome, where all three sources gave the right address. Safari is installed but was not running, and Arc, Edge, Brave and Firefox are not installed, so those are not verified yet. The address bar labels for Safari and Firefox come from memory and need a check on a Mac that has them.

## 2026-11-28: Ask Chromium and Electron apps to build their accessibility tree

Chrome and Electron apps only expose web page text when they think a screen reader is on. `AccessibilityReader` sets `AXManualAccessibility` on the front app, which tells them to build it. Apps that do not know the attribute ignore it. We use this instead of `AXEnhancedUserInterface`, which is known to break window animations and window managers.

## 2026-11-28: `ChangeDetector` hashes with SHA-256 and only remembers saved snapshots

The fingerprint is a SHA-256 of bundle ID, window title, URL and text with whitespace collapsed. Swift's `Hasher` changes its seed every launch, so its values could not be compared after a restart. The detector has separate `hasChanged` and `markSaved` calls, so a snapshot that the exclusion list drops does not count as the last saved one.

## 2026-11-28: `exclusionReason` added next to `shouldExclude`

`ExclusionList.exclusionReason(bundleID:windowTitle:url:)` returns an `ExclusionReason` or nil. `shouldExclude` still returns a `Bool` and now calls it. Changing `shouldExclude` itself to return an optional would have broken callers being written in parallel. The app check runs first, so a password manager is dropped even when its window cannot be read.

## 2026-11-28: Starter exclusion list

The defaults now cover 1Password 7 and 8, Bitwarden, Keychain Access, Passwords, LastPass, Dashlane, KeePassXC, MacPass, Keeper, Enpass and Proton Pass. Only Passwords and Keychain Access bundle IDs were checked on this Mac with `mdls`. The others come from the apps' published IDs and should be checked when someone has the app. The host list has 13 large US banks and payment sites plus healthcare.gov and kp.org. It is a starting point. People add their own bank and doctor's portal to `hosts`.

## 2026-11-28: Private windows are detected by title only

The defaults match "Private Browsing" (Firefox), "Incognito" (Chrome, Arc) and "InPrivate" (Edge), ignoring case. We did not open a private window on this Mac to look for an accessibility attribute that marks it, so there is no extra hint yet. We have not checked what Safari and Brave put in a private window's title, so those may slip through. That is a known gap to close with a real check.

## 2026-11-28: One pipeline with a fixed order, returning an outcome

`CapturePipeline` runs snapshot, exclusion, change check, redaction and storage in that order, and both programs call it. Exclusion runs before the change check, so an excluded window never even becomes the "last saved" fingerprint. The fingerprint is taken from the raw snapshot and only updated after a successful insert, so a failed write is retried on the next tick. `captureOnce()` returns a `CaptureOutcome` instead of a Bool, so the CLI can print "skipped: privateWindow" and the menu can show why nothing was saved.

## 2026-11-28: Window titles and URLs are redacted too

The redactor runs on the text, the window title and the URL. A token in a link (`https://user:pass@host`) or a password in a document title would otherwise be stored in plain words and show up in search.

## 2026-11-28: A snapshot with no title and no text is not saved

The desktop or an app with no readable window gives an empty snapshot. Saving it would add rows that no search can ever find. A window with a title but no readable text is still saved, because the title alone answers "what was I doing at 3pm".

## 2026-11-28: The app captures on an actor, not the main thread

Reading another app's accessibility tree took 0.14 s on a busy Chrome page and can take up to 0.5 s. On the main thread that would freeze the menu bar icon every 2 seconds. `CaptureWorker` is an actor that owns the pipeline, so captures run one at a time on a background thread and the menu stays responsive. The database opens on the first capture, inside the actor, so the Keychain read also stays off the main thread.

## 2026-11-28: The app asks for Accessibility once at launch

If the app is not trusted, it calls `AXIsProcessTrustedWithOptions` with the prompt option once at launch. macOS then shows its own dialog and adds Recall to the Accessibility list, so the user only flips a switch instead of hunting for the app with +. The menu also has "Open Accessibility Settings…", which opens that pane directly. There is no Info.plist usage text for Accessibility, because macOS does not have such a key.

## 2026-11-28: The CLI and the app share one Keychain item through one signing identity

We tried the first option from the brief and it worked, so we did not build the others. `scripts/build-app.sh` signs the app and the CLI with the same Apple Development certificate and the same identifier (`io.github.harsha0912.recall`), so `codesign -d -r-` prints the same designated requirement for both. On this Mac the bundled CLI created the key, the app read it 14 ms after launch, and after a rebuild that changed the app's CDHash the app read it again, all without a prompt.

We did not make the CLI the same binary as the app in a different mode. It would work for the Keychain too, but it mixes AppKit startup with argument parsing in one `main`, which is harder for a beginner to follow. A keychain access group needs a provisioning profile and the data protection keychain, which a free project cannot count on.

## 2026-11-28: The certificate is detected, never written into the repo

The script takes the SHA-1 hash of the first "Apple Development" identity from `security find-identity -v -p codesigning`, so no name or email ends up in the repo or in build logs. `RECALL_SIGN_IDENTITY` overrides it, and `-` forces ad hoc signing. Ad hoc signing prints a loud warning, because the Keychain then prompts after every rebuild and the Accessibility grant stops matching.

## 2026-11-28: Hardened runtime only with a real certificate

With a real certificate the script signs with `--options runtime`. It blocks code injection into a process that holds the Accessibility permission and the database key, and it costs nothing here: the app, the CLI and the re-signed SQLCipher framework all load and run with it. The hardened runtime only loads libraries signed by the same team, and ad hoc signatures have no team, so ad hoc builds leave it off.

## 2026-11-28: The CLI sits in Contents/MacOS next to the app

Both binaries share one rpath (`@executable_path/../Frameworks`) and one signing setup. A symlink to it from a folder on PATH works, because the loader resolves the link before looking for the framework. We checked that with a symlink.

## 2026-11-28: The app bundle is built into build/, not dist/

The brief and the README say `build/Recall.app`, so `.gitignore` now ignores `build/` instead of `dist/`.

## 2026-11-28: `capture --interval` runs the run loop between captures

`NSWorkspace.frontmostApplication` is only updated when the process runs its run loop. Sleeping between captures would keep reporting the app that was in front at launch. `RunLoop.main.run(until:)` waits the same time and lets those updates in. In a real run the CLI followed the front app from Claude to Finder to TextEdit. The loop also flushes stdout after each line, because output sent to a file or a pipe was held back until exit.

## 2026-11-28: `recall status` never creates a database

It only opens `recall.db` when the file already exists. Otherwise a status check would create the folder, the database and a Keychain key as a side effect.

## 2026-11-28: `--since` takes short relative times

`30m`, `2h`, `3d`, `today`, `yesterday` and `YYYY-MM-DD` cover how people ask about their own history. Full ISO timestamps can come later if someone needs them.

## 2026-11-28: `SearchHit` got a public initializer

Tests in RecallKit and the future server need to build hits without a database. It is a plain value type, so a public memberwise init exposes nothing new.

## 2026-11-28: Every redaction regex has bounded repeats

A review found that 50,000 characters of `a.` took 83 seconds to redact, `word-` took 33 and `eyJ-` took 55. The URL, key-assignment and JWT rules had an unbounded repeat before a fixed piece of text, so the regex engine tried every start position and scanned to the end of the run from each. Each rule now has upper bounds (`{0,40}` around a key name, `{0,31}` for a URL scheme) or a lookbehind that lets a match start only at the beginning of a run. `RedactorPerformanceTests` feeds every rule 16 kinds of hostile text and fails at 2 seconds. On this Mac each takes under 0.1 seconds.

## 2026-11-28: Card numbers allow real separators and are picked group by group

Cards leaked as `4242.4242.4242.4242`, with non-breaking spaces, with ` - ` between groups, glued to a word (`card4242...`) and in a four-box checkout form, which the text walker joins with line breaks. The regex now finds runs of 3 to 19 digit groups joined by up to 3 separator characters (whitespace, line breaks, non-breaking spaces, dots, dashes), with digit lookarounds instead of `\b`. `CardNumberFinder` then masks the longest stretch of whole groups that is 13 to 19 digits, starts like a card (3, 4, 5, 6, or 2221 to 2720) and passes Luhn. Groups are never split, so `4242 4242 4242 4242 123` keeps the `123`. The prefix check halves the false alarms from random numbers that pass Luhn, such as a row of years. A long column of 4-digit numbers can still produce a false mask when four cells in a row happen to look like a card. That costs a few hidden numbers, which is the safer mistake.

## 2026-11-28: Private keys without a BEGIN line

PGP armor (`BEGIN PGP PRIVATE KEY BLOCK`) is matched by the same block rule as PEM. PuTTY key files have no BEGIN line, so a rule masks `Private-Lines: N`, the base64 lines under it and `Private-MAC`. When a PEM key's BEGIN line has scrolled off screen, a rule masks the END line and the contiguous base64 lines above it, up to 400 lines of up to 100 characters. A lookbehind stops a match from starting inside the key, so each key is scanned once.

## 2026-11-28: More password and token shapes

- `password: correct horse battery` masks to the end of the line, up to 64 characters, stopping early at `, ` or `; ` so `password: x, port: 22` keeps the port. It never crosses a line break. Before, `Password:` on a form label masked the first word of the next line.
- "my password is hunter2" masks the next word or quoted phrase. It also masks the word in "the password is incorrect", which we accept.
- URL query and fragment values for `pass`, `pw`, `password`, `token`, `code`, `sig`, `signature`, `X-Amz-Signature`, `access_token`, `client_secret` and a few more. Token-like values need at least 6 characters, so `?code=US` survives.
- `curl -u user:pass`, and `mysql -pPASS` on a line that runs mysql. The mysql rule is case sensitive, because `-P` is the port and a bare `-p` prompts.
- Slack webhook URLs.
- URL credentials with an empty user (`redis://:pass@host`) and passwords with `/` or `@`. The match runs to the last `@` before the host, but not past `?` or `#`, so an email address in a query string is not taken for a password.
- A prefixed API key that wraps at a line break continues onto the next line when that line is nothing but key characters. The cost: a one-word line right under a key, like "Thanks", is masked too. AWS and Google keys have fixed lengths and are not covered by the wrap.

## 2026-11-28: A 5-second busy timeout on every connection

The app and `recall capture` write to the same file. Without `sqlite3_busy_timeout` the second writer failed at once with "database is locked", and the CLI loop exited. A write takes milliseconds, so 5 seconds is plenty and still gives up on a hung connection. The CLI loop also prints a failed tick to stderr and keeps going.

## 2026-11-28: Search turns punctuation into a phrase

This replaces part of "Search quotes every word the user types". The index splits `github.com` into `github` and `com`, but `SearchQuery` dropped the dot and searched for `githubcom`. Now each punctuation mark inside a typed word becomes a space and the pieces stay together as one quoted phrase, `"github com"`. `don't`, `e-mail` and `REDACTED:card` work the same way. `_` is treated as punctuation too, as the tokenizer does.

## 2026-11-28: A missing key next to an existing database is an error

Before, if the Keychain item was gone, `loadOrCreateKey` made a new key, and opening then failed with "wrong key" while the new key replaced nothing. Now `MomentStore` throws `keyMissingForExistingDatabase` with steps for the user. An empty leftover file still gets a new key, since it holds nothing.

## 2026-11-28: The login keychain is backed up

This corrects the earlier claim, in ARCHITECTURE.md and a code comment, that the key "never goes into a backup". Without `kSecUseDataProtectionKeychain` the item is in the file-based login keychain, which ignores `kSecAttrAccessible` and is backed up by Time Machine, encrypted with the login password. We dropped the attribute instead of keeping a setting that does nothing, and the README says this plainly.

## 2026-11-28: Exclusions ignore bundle ID case and trailing host dots

macOS treats bundle IDs as case-insensitive, so `ExclusionList` lowercases both sides. `chase.com.` is the same host as `chase.com`, so trailing dots are dropped on both sides. `shouldExclude` and `excludesURL` are removed: nothing but tests called them, and the pipeline uses `exclusionReason`.

## 2026-11-28: A browser page with no readable address is skipped

When a known browser is in front and `BrowserURLReader` finds no `http` or `https` address, we cannot check the blocked sites. Before, the page was saved anyway. Now the pipeline returns `excluded(.browserURLUnavailable)` and the reader does not read the page text. The cost is that new tabs, settings pages and browsers whose tree we read wrong leave no record. A gap in history is better than a bank page in it.

## 2026-11-28: What we checked about Safari private windows

We did not open a private window. Safari's localized strings on this Mac (macOS 26) include `"%@, Private Browsing"` and a key named `"Private Browsing (window title)"`. That suggests Safari adds "Private Browsing" to the window title, which our existing marker matches, but it is unverified. Brave is unchecked. The title markers stay, and the README lists the gap.

## 2026-11-28: User settings live in config.json

The README and code comments promised that people can add their own bank, but nothing loaded a setting. `<data folder>/config.json` now holds `excludedBundleIDs`, `excludedHosts` and `captureIntervalSeconds`. Lists are added to the defaults, never instead of them, so a short file cannot unblock a password manager. No file means the defaults. A file that is not JSON, has a wrong type or an unknown key is an error that names the file. A misspelled key that was silently ignored could leave a bank unblocked. `recall config path` and `recall config show` help people find and check it. JSON instead of a settings window, because there is no settings window yet.

## 2026-11-28: The app opens the database once and offers Retry

After an open failure the app used to try again every tick. On an ad hoc build that could show a Keychain password prompt every 2 seconds. Now it stops, shows the error and a Retry item. It counts the moments once at open and adds one per saved moment, instead of running `SELECT count(*)` every tick. The state line is set from the capture result only, so it no longer flickers to "Recording" before an error. The timer runs in the common run loop modes so it keeps firing while the menu is open.

## 2026-11-28: Streaming text updates the last moment

While a chat reply is written, the same window changed every 2 seconds and each tick saved a near-copy. Now the pipeline updates the last saved moment in place when the app, window title and URL match, the last save or update was under 60 seconds ago, and every line of the old text is still on screen except at most one line that grew. The start time stays, `updated_at` records the latest change, and the FTS update trigger keeps search in sync. We picked "no old line lost" over a similarity score such as 90% shared lines, because a chat that scrolls would lose its top lines from search under a similarity rule. Schema version 2 adds the `updated_at` column, and a version 1 file upgrades in place.

## 2026-11-28: The app reports its state in app-status.json

`recall status` runs in a terminal, and macOS answers "is this process trusted for Accessibility?" for the terminal, not for Recall.app. The app now writes `app-status.json` (0600) in the data folder with its pid, version, Accessibility trust, state, last error and last capture time. It writes on launch, on each change and at least every 30 seconds. `recall status` prints it, calls it stale when the pid is gone or the file is more than 2 minutes old, and labels the terminal's own trust as "This terminal". The file holds no captured text.

## 2026-11-28: Stricter CLI edges

`--since 2026-02-31` used to roll over to March 3rd. Dates are now built from their parts and checked. `--json` with no hits prints `[]`. `recall search` on a Mac that never recorded prints "No recordings yet." (or `[]` with `--json`) and creates no folder, database or Keychain key. `recall.db` is created 0600 before SQLite opens it, so SQLite gives the `-wal` and `-shm` files the same mode. Opening also tightens an existing folder to 0700 and existing database files to 0600.

## 2026-11-28: Text-first capture stays the search source, and a visual record is added beside it

Harsha wants to see the exact pixels of a past moment. Text alone loses charts, designs and video. So milestone 2 adds a visual record next to the text, and text stays what search reads. This replaces the earlier idea of optional low-resolution keyframes.

The design we evaluated (GitHub issue #22):

- One ScreenCaptureKit stream per display. A frame is kept only when the screen changed.
- Kept frames go into HEVC segments of about 5 minutes, each file encrypted with CryptoKit.
- A `frames` table maps a timestamp to a segment file and an offset, and to the `moments` row captured at that time (`id`, `captured_at`, `display_id`, `segment_file`, `offset_ms`, `moment_id` with `ON DELETE SET NULL`). It will be schema version 3. `Schema.swift` sketches it and a test proves the migration slot works. Milestone 1 creates no table.

Privacy rules:

- Excluded apps and private windows are removed from the capture by `SCContentFilter`, so their pixels never exist. They are not blurred afterwards.
- Pause, and "delete the last 5, 15 or 60 minutes", delete the matching video ranges too.
- Known limit: a secret visible in an app that is not excluded ends up in the video, because text redaction cannot scrub pixels. Blurring OCR boxes that the redactor flags is to be tested for its CPU cost.

Tier defaults: heavy gets near-native resolution, up to 1 frame per second on change, kept 14 days. Light (the 8 GB M2 Air) gets half resolution, up to 0.5 frames per second, kept 7 days. The visual record is on by default, with a text-only mode. Disk and CPU numbers come from a measured 10-minute spike before the README promises anything.

## 2026-11-29: Speech engine per tier, from the benchmark in bench/

Both tiers use FluidAudio Parakeet v2 for speech to text, fed 30 second chunks, and FluidAudio's offline diarizer for speaker labels. The measurements are in `bench/results/RESULTS.md` and the reasoning is in `bench/README.md`.

Why Parakeet v2:

- The choice rests on the chunked test, because Recall transcribes live in chunks. In 30 s chunks on this M5 Max, Parakeet v2 scored 17.8% WER on a four-person meeting with heavy crosstalk (AMI ES2004a) and 3.6% on clean read speech (LibriSpeech). Text arrived a median 0.18 s after a chunk ended. Peak memory was 152 MB.
- WhisperKit large-v3-turbo was better on clean speech (1.8%) and worse on the meeting (21.0%), and its text arrived a median 1.3 s after the chunk, 3.2 s at the 95th percentile.
- Parakeet v3, the multilingual model, was worse than v2 in every chunked condition and returned empty text for some chunks that had speech. If Recall needs a language other than English, the heavy tier should switch to WhisperKit large-v3-turbo, not to Parakeet v3.
- FluidAudio is a Swift package that runs on CoreML, so it goes into the app with no Python runtime.

Why 30 second chunks: 30 s matched or beat 15 s for every engine. Cutting at pauses with a voice detector helped clean speech but cost 5 to 13 points on the meeting, because the detector dropped 14% of the spoken words. So the recorder should cut chunks near 30 s and must not throw away audio a voice detector calls silence, apart from stretches that are plainly silent.

Why the offline diarizer: 26.9% DER and 4 of 4 speakers found on the meeting, against 34.4% for FluidAudio's streaming mode and 34.0% for sherpa-onnx after tuning its threshold on a different meeting. Recall runs it over finished stretches of audio.

What is an estimate: the light tier. Nobody has run this on the 8 GB M2 Air. The pick rests on the memory measured here and on speed measured here times an assumed slowdown of 10. Issue #17 replaces the estimate with a run on the Air.

Limits of the measurement: two clips of about 10 minutes, one machine, and the machine was not idle. Meeting WER is dominated by overlapped speech, where every engine drops 37% to 48% of the words.

# Milestone 2

Each milestone 2 area has its own section below. Add entries only under your own heading, newest at the bottom of it, so branches merge without conflicts.

## Milestone 2: Shared contracts

### 2026-11-28: One connection shared by every store

`RecallDatabase` opens `recall.db` once and hands out `MomentStore`, `AudioSegmentStore`, `TranscriptStore` and `VideoStore`. "Delete the last 5 minutes" must change four tables in one transaction, and a transaction belongs to one connection. Several recorders on different threads now share that connection, so `Database` has a recursive lock and every store method runs inside it. Without the lock, an audio insert on one thread could land inside the delete transaction on another and be rolled back with it. The stores are marked `@unchecked Sendable` because the lock, not the compiler, makes them safe. `MomentStore(databaseURL:keyStore:)` and `MomentStore.open(in:)` still work.

### 2026-11-28: Schema version 3 and the reserved version 4

Version 3 adds the four media tables in one step, so an existing version 2 file upgrades in place (tested with a version 2 file built in the test). `frames.moment_rowid` uses the integer `rowid` of `moments`, as the old sketch planned. `PRAGMA foreign_keys` is now on for every connection, because SQLite ignores `ON DELETE` without it. Version 4 is reserved for meaning search, so two branches never both add "the next version". A Recall build from before this change refuses to open a version 3 file. So after the first run of a new build, an old build cannot reopen the database; a build that is already running keeps working until it quits.

### 2026-11-28: Partly overlapping segments are deleted whole

A 5-minute video segment that overlaps "the last 5 minutes" by 30 seconds is deleted whole. Cutting an encrypted file means decrypting, re-encoding and re-encrypting it, and deleting a little too much is the safer mistake. A moment counts as overlapping when any part of its life, from `timestamp` to `updatedAt`, falls in the range, so a chat window that kept growing into the range goes too. Transcripts keep their text when only their audio file is deleted.

### 2026-11-28: Media files are chunked AES-GCM with a separate key

CryptoKit has no streaming AES-GCM, and a 5-minute video must not sit in memory. So `EncryptedFileStore` seals 1 MiB plaintext chunks one by one, each with a fresh random nonce. Each seal authenticates the header (format version, chunk size and a random file ID), the chunk number and a "last chunk" flag. That catches a flipped byte, swapped chunks, a chunk pasted from another file, and a file cut at a chunk boundary. Random 96-bit nonces are safe for far more chunks than one key will ever seal here. The media key is a second Keychain item (account `media-key`) so the database key's account, which the live database depends on, never changes. Files are written to a hidden `.partial` file and renamed, so a crash never leaves half a file at the real path.

### 2026-11-28: The media key is read on first write, not at launch

`CaptureContext.mediaFiles` is a `LazyMediaFiles` that opens the store the first time a recorder asks. A launch that records no media, such as every launch until audio and video land, never reads or creates that Keychain item. Deleting files needs no key at all (`MediaFolder`), so `recall delete` works even if the media key is gone.

### 2026-11-28: control.json is checked twice a second instead of watched

`RecordingControl.observe` reads the file every 0.5 seconds and reports a change. A file system watcher loses the file when it is replaced, which is how an atomic write saves it, and re-arming it is fiddly code for a beginner. Reading a 70-byte file twice a second costs nothing measurable. On this Mac, `recall status` showed the app paused 4 seconds after `recall pause`, the first time we looked (the poll plus the 2-second capture tick). A file that cannot be read counts as paused, because recording again after the user paused is worse than a gap. Two writers in the same instant can lose one change; people flip these switches by hand, so there are no file locks.

### 2026-11-28: CaptureSource lives in RecallCore and takes the whole switch set

The brief named `setPaused`. The protocol has `apply(_ state: RecordingState)` instead, because the audio recorder also needs `callMode` and the frame recorder needs `visualRecordEnabled`, and three methods would grow with every new switch. `CaptureSource` and `RecordingState` are in RecallCore, not RecallKit, because `AudioRecorder` (RecallAudio) and `FrameRecorder` (RecallScreen) must conform, and those modules cannot depend on RecallKit without a cycle.

### 2026-11-28: Recorders get one CaptureContext, and the module graph changed for it

Every recorder takes `init(context: CaptureContext)`. When a recorder needs something new, the field goes into `CaptureContext` and the app's list in `LiveSources.standard` stays the same. `CaptureContext` holds the database and the media files, so it sits in RecallStorage, and RecallAudio and RecallScreen now depend on RecallStorage. RecallServer now depends on RecallKit, so the server can pause and delete through the same code as the CLI. The app adds `LocalServer` to the list itself, because RecallKit cannot import RecallServer.

### 2026-11-28: Audio contracts for live chunks

`TranscriptionEngine.transcribe(samples:)` takes one chunk of 16 kHz mono samples and returns segments with times relative to the chunk. One fixed sample rate means each engine does not need its own resampling. `prepare()` loads the model once, before the first chunk, so the first chunk is not late. `Diarizer.speakerTurns(samples:)` has the same shape; keeping a speaker's label stable across chunks is the diarizer's job. `AudioChunkHandler.handle` is `async throws` and the recorder calls it from its own task, so a slow model never blocks the audio thread. `AudioRecorder` uses `TranscribingChunkHandler` unless a test passes another handler, so the audio and transcription areas meet at that one call.

### 2026-11-28: One tier setting drives every per-tier default

`transcriptionTier` already existed, so it also picks the visual record and retention defaults. "light" on a big Mac then makes all of Recall light, which is what testing the 8 GB Air's settings needs. Every number is in `TierDefaults`. Values outside `SettingLimits` (scale 0.1 to 1, 0.1 to 5 frames per second, 1 to 3,650 days) are errors, and unknown keys inside `visualRecord` and `audio` are errors like top-level ones.

### 2026-11-28: The microphone entitlement goes on the app only

Under the hardened runtime, macOS blocks microphone input unless the app is signed with `com.apple.security.device.audio-input`, even when the switch in System Settings is on. `scripts/build-app.sh` signs only `Recall.app` with `scripts/Recall.entitlements`, because the CLI never records. Entitlements do not change the designated requirement, so the Accessibility grant and the Keychain access list still match. We checked: the new build's designated requirement is the same as the milestone 1 build's, and it captured screen text with Accessibility on a throwaway data folder.

### 2026-11-28: The app reports all three permissions and one line per source

`app-status.json` gained `screenRecording`, `microphone` and `sources`. They are optional, so a file written by a milestone 1 build still loads, and `recall status` prints "unknown" for them. Checking never shows a dialog (`CGPreflightScreenCaptureAccess`, `AVCaptureDevice.authorizationStatus`); only "Request permissions…" in the app asks, and it ends by opening the System Settings page of the first permission still missing, because macOS shows its dialog only once.

### 2026-11-28: `recall delete` needs `--yes`

Without `--yes` it prints what it would delete and exits with an error, so a pasted command cannot wipe history by accident. `--last` takes minutes or hours up to a week, not just 5, 15 and 60, because the same parser serves the menu and the server.

### 2026-11-28: Every module has a test target

RecallServer, RecallCLI and RecallApp got test targets. The two programs keep their logic in RecallKit, so their tests only check wiring that has to live in the program: the command list and which settings page "Request permissions…" opens.

### 2026-11-29: Integration corrections

The branches merged into one app, and some entries above no longer match the code. This file is append-only, so the old entries stay as they were and this entry says what is true now. Each line names the old entry.

- "Module layout": RecallAudio and RecallServer are no longer stubs. They hold audio capture, transcription and the server. Two targets were added since: RecallEmbeddings (meaning search) and RecallTestHelper, a tests-only program in `Tests/RecallTestHelper` that the storage tests start several times at once to race processes on one data folder. It is never shipped in Recall.app. ARCHITECTURE.md lists every target with its dependencies.
- "No build cache in CI yet": swift-argument-parser is no longer the only dependency. `Package.swift` lists four: swift-argument-parser, SQLCipher.swift, FluidAudio and swift-embeddings. They pull in more packages, which `Package.resolved` pins, such as swift-transformers and swift-crypto. CI still has no build cache.
- "macOS 14 is the minimum": still true for running Recall. Building needs Xcode 26 or newer, because the manifest moved to `swift-tools-version: 6.2` ("FluidAudio pinned exactly, with only the Diarizer trait"), and Xcode 26 needs a newer macOS than 14. Meaning search needs macOS 15 to run ("Models run through swift-embeddings").
- "The app captures on an actor, not the main thread": there is no `CaptureWorker`. `ScreenTextSource` is the actor that runs the screen text pipeline, as one of the sources in `LiveSources`. The app opens the database once at launch, off the main thread, before it starts the sources, not on the first capture.
- "Schema version 3 and the reserved version 4": version 4 is taken. It adds the meaning search vectors (`Schema+Embeddings.swift`).
- "No text from audio with sound stays pending": the attempt counter it mentions would now need a schema version after 4, not "version 4 is reserved".
- "Parakeet v2 on both tiers, v3 only when asked": the app has a switch now. `"audio": {"multilingual": true}` in `config.json` runs Parakeet v3 in the app. `recall transcribe --pending` does not read `config.json` yet, so it uses its own `--tier` and `--multilingual` flags. The README lists this as a known limit.
- "Speaker names come from two passes" and "The offline diarizer lets go of its models after each stretch": the second, offline pass runs on the heavy tier only. `TierDefaults.relabelsSpeakers` is off for light. See "The offline speaker relabel pass runs on the heavy tier only".
- "discardBufferedAudio() exists, but the delete path does not call it yet" and the last sentence of "Range delete and retention": every delete now drops what the recorders hold in memory first, through `CaptureSource.discardBuffered()`. `recall delete` asks a running app through `control.json` and `BufferDiscardRequest`. If the app does not answer within 3 seconds, the command deletes what is saved anyway and tells the user to pause first. See "Every delete drops what the recorders hold in memory first".
- "Retention deletes only segments that ended before the cutoff": `VideoRetention.purgeVideo(olderThan:)` exists now. `RetentionJob` still deletes video itself, with `VideoStore.deleteSegments(endedBefore:)` inside its own transaction, which is the same rule `purgeVideo` runs.
- "uninstall.sh keeps data unless told, and protects the real keys": the app no longer always uses one Keychain service. The app, every `recall` command and `scripts/uninstall.sh` read `RECALL_KEYCHAIN_SERVICE`. Without it, every data folder shares the standard service `io.github.harsha0912.recall`, so the script's rule of keeping the keys when only `RECALL_DATA_DIR` is set is still right.
- "Keyword search behind SearchProviding until meaning search merges": the app, `recall server run` and `recall mcp` pass `ServiceSearch`, which runs the same `SearchService` as `recall search`. `mode` defaults to `hybrid`. Until the meaning model is on disk, hybrid runs as keyword with a note and `mode=meaning` is a 400. `KeywordSearch` is used only by the server tests.

## Milestone 2: Audio capture

### 2026-11-29: Chunks of about 30 seconds, never trimmed inside

A benchmark on this Mac with the chosen engine (Parakeet v2) settled the chunk rule. Fixed 30 s chunks scored 17.8% word error rate on a four-person meeting and 3.6% on clean speech. 15 s chunks were worse for every engine (24.1% on the meeting) and sometimes came back empty. Chunks cut by a voice detector with the silence removed scored 27.5% on the meeting, because the detector dropped 14% of the spoken words. So `AudioChunker` aims for 30 s with a hard maximum of 30 s. It cuts at the first pause of at least 0.3 s found between 20 and 30 s, so a word is not split, and at 30 s otherwise. It never removes audio inside a chunk because a detector calls it non-speech. This replaces the brief's "cut at silences, drop silence, 15 to 30 s".

### 2026-11-29: Skip a chunk only when the whole chunk is plainly silent

A chunk is skipped only when its loudest 30 ms frame is quieter than -50 dBFS. Speech near a laptop microphone measures well above that, so this errs on the side of keeping audio. On this Mac, two minutes of a quiet room with nobody talking saved no chunks, and an 8 s clip of the same room measured -48.8 dB mean and -32.6 dB peak with ffmpeg. `--keep-silence` on `recall audio record` turns the gate off for testing.

### 2026-11-29: An energy detector finds the pauses, not a model

The detector only picks where to cut. A wrong answer moves a cut by a few seconds and never loses audio, so a model such as Silero would add a download and a dependency for no gain in what gets transcribed. `EnergyVoiceDetector` calls a frame speech when it is 10 dB above a running noise floor and above -55 dBFS. The floor follows quieter frames at once and rises about 3 dB a second, so a fan that starts becomes background within about 6 s. It sits behind `VoiceActivityDetector`, so a model can replace it without touching the chunker, and tests use a fixed-threshold detector so chunk lengths are exact.

### 2026-11-29: The microphone through AVAudioEngine

An input tap on `AVAudioEngine` hands over PCM buffers in the device's format, and `AVAudioConverter` turns them into 16 kHz mono with a proper filter. The engine posts `AVAudioEngineConfigurationChange` when headphones or AirPods change the input, which is the hook device changes need. `AVCaptureSession` would also work but is built around video and sample buffers, which is more code for the same samples.

### 2026-11-29: System audio through ScreenCaptureKit, not Core Audio process taps

An `SCStream` with `capturesAudio` and `excludesCurrentProcessAudio` records everything the Mac plays except Recall itself. It needs Screen Recording, which the visual record needs anyway, so one switch in System Settings covers both. Core Audio process taps (`AudioHardwareCreateProcessTap`, macOS 14.4 and later) have a lighter "System Audio Recording Only" permission, but that would be a second prompt for most users, and the tap needs an aggregate device built through a C API that is hard for a beginner to follow. The cost of ScreenCaptureKit is that a stream must name a display, so it asks for a 2 by 2 pixel picture once a second and ignores it.

### 2026-11-29: excludesCurrentProcessAudio stays off

With `excludesCurrentProcessAudio` on, `recall audio record --stream system` saved digital silence (-91 dB mean and peak) while `afplay`, started from the same terminal, played speech. A test program counted about 300 audio buffers in 6 s from ScreenCaptureKit, every sample exactly zero, at 16 kHz mono and at 48 kHz stereo alike. With the flag off, the same program saw a peak of 0.196. So macOS left out more than Recall's own process: it also silenced a player launched next to it. Recall plays no sound, so there is nothing to exclude, and the flag is off. After the change, the same recording measured -38.7 dB mean and -14.2 dB peak.

### 2026-11-29: AAC in m4a at 24 kbps

AAC is built into macOS, so there is no new library, and QuickTime, AVFoundation and ffmpeg all open the file. Opus is a little better for speech at low bit rates but needs libopus. At 24 kbps mono a 30 s chunk is about 90 KB plus about 23 KB that AVAudioFile reserves for metadata. A silent 20 s test chunk was 25 KB.

### 2026-11-29: The plain m4a lives for a moment in a 0700 temp folder

AVFoundation writes m4a files to disk, not to memory. `AudioSegmentSaver` writes it to `$TMPDIR/recall-audio/<id>/`, a 0700 folder, encrypts it, and deletes it in a `defer`, whether or not encryption worked. Leftovers from a crash are deleted at start. The id is a hash of the data folder's path, so a test build recording into a throwaway folder never deletes the live app's file in the middle of a save. A test checks that no `.m4a` is left anywhere after recording.

### 2026-11-29: Pause throws away buffered audio; call mode off, sleep and quit save it

Pause means "stop recording now", so the chunk in progress and the chunks waiting for the transcription handler are dropped. Turning call mode off, sleep, a device change and quitting are not requests to forget, so they save the open chunk first. A last chunk shorter than 1 s is not saved: it holds part of a word at most.

### 2026-11-29: discardBufferedAudio() exists, but the delete path does not call it yet

Superseded at integration: every delete now calls `discardBuffered()` first. See "Milestone 2: Integration".

"Delete the last N minutes" must not leave audio in memory that later becomes a clip or a transcript. `AudioRecorder.discardBufferedAudio()` drops the open chunks, audio still on its way from the device, and the chunks waiting for the handler, and keeps recording. The shared contracts give no clean place to call it: `RecentDeleter` knows only the database and the media folder, and `recall delete` runs in a different process from the app. The hook it needs is a `discardBuffered()` on `CaptureSource` that `LiveSources` calls after an in-app delete, plus a request in `control.json` (for example a "discard before" time) so a delete from the CLI reaches the app. Until then, `recall pause` before deleting does the same job. The chunk the handler is working on at that moment still finishes.

### 2026-11-29: Retries are slow on purpose

A missing permission is checked again every 30 s, and checking never shows a dialog. A failed start, such as a microphone another app holds, waits 5 s, then 10, 20, 40 and at most 60 s. A device change restarts after 1 s. The count resets after 30 s of good recording. No path loops without a wait.

### 2026-11-29: The CLI is signed with the microphone entitlement too

This changes the shared contracts entry above. `recall audio record` records the microphone, and the hardened runtime blocks it without `com.apple.security.device.audio-input`. Entitlements do not change the designated requirement, so Keychain access is unchanged.

### 2026-11-29: The audio commands take --keychain-service

A throwaway `--data-dir` would still create a media key in the real Keychain item. `--keychain-service <name>` keeps a test's keys in a separate item that can be deleted afterwards.

### 2026-11-29: CPU cost

`/usr/bin/time -l` on a 2 minute `recall audio record --stream both --keep-silence` (both streams, 13 chunks saved): 120.70 s real, 0.87 s user, 0.38 s sys, so about 1% of one core, with 69 MB peak resident memory. The same run with the silence gate on (nothing saved): 0.84 s user, 0.36 s sys. Transcription is not included.

## Milestone 2: Transcription and speaker labels

### 2026-11-29: Parakeet v2 on both tiers, v3 only when asked

The first plan gave the heavy tier Parakeet v3 for its 25 languages. The chunked benchmark changed that. On 30-second chunks, with the model kept loaded, v2 scored 17.8% word error on the four-person meeting and 3.6% on clean read speech, 0.18 s from the end of a chunk to its text, in 152 MB. v3 scored 18.5% and 3.9%, was worse than v2 in every chunked test, and sometimes returned no text at all for a chunk with speech in it, with no error. So both tiers run v2. `recall transcribe --multilingual` runs v3. The app has no switch for it yet, because that needs a new key in the shared `RecallConfig`, and the contracts branch owns that file.

For a heavy-tier multilingual engine, WhisperKit large-v3-turbo is the better pick: 21.0% and 1.8% in the same test, at 1.32 s a chunk, which is fine for a Mac with memory to spare. It is not built here. It would be one more file in `RecallAudio/Engines` behind `TranscriptionEngine`.

15-second chunks were worse than 30-second ones for every engine, so the pipeline expects chunks of about 30 seconds. The audio capture work cuts near 30 s at a pause.

### 2026-11-29: FluidAudio pinned exactly, with only the Diarizer trait

`Package.swift` pins FluidAudio to 0.18.3, the version bench/ measured, and turns on only its `Diarizer` trait, which leaves out text to speech. Package traits need `swift-tools-version: 6.2`, so the manifest moved up from 6.0. Xcode 26.3 on this Mac and the macos-26 CI image both have Swift 6.2. Only the files in `RecallAudio/Engines` import FluidAudio. The rest of the code sees `TranscriptionEngine` and `Diarizer`, so swapping an engine touches one folder.

### 2026-11-29: Models live in FluidAudio's own folder

The brief allowed `<data dir>/models` or FluidAudio's cache. The models go in FluidAudio's folder (`~/Library/Application Support/FluidAudio/Models`), so the app, the CLI and bench/ share one copy instead of one per data folder. On this Mac, Parakeet v2 takes 451 MB and the speaker models 34 MB. They download from Hugging Face on first use, with no account. The CLI prints progress on standard error. If a download fails, for example offline, the engine waits 60 seconds before trying again instead of trying on every chunk, and the audio stays saved for `recall transcribe --pending`. CI never loads a model: every test uses a fake engine and diarizer, and the two live tests run only with `RECALL_LIVE_ASR=1`.

### 2026-11-29: Speaker names come from two passes

Recall hears 30-second chunks, but the offline diarizer, which looks at a whole recording at once, is the more accurate one: 26.9% diarization error on the meeting with all 4 speakers found, against 34.4% and 5 speakers for the live one. So each chunk gets names right away from the live diarizer, which matches voices against those it heard before. When a stretch of continuous audio ends, the offline diarizer labels the whole stretch and the saved rows are renamed. A stretch ends when a chunk does not follow on from the last one within 1 second (a pause, or chunks that waited on disk), when it reaches 10 minutes, or when the recorder calls `finishStretches()`.

Renaming keeps the names people already saw. Each offline speaker takes the live name it shares the most speech with, the one with the most speech choosing first, and a speaker whose best name is taken gets a new one (`SpeakerRelabel`). On the 10-minute meeting in 30-second chunks, the live pass alone named 5 speakers and the relabelled result named 4. Speech given to the wrong speaker fell from 5.4% to 3.0% of speech time, measured on the transcript rows.

Limits:
- A row's name can change up to 10 minutes after it was saved.
- Names can have gaps. If the live pass made a "Speaker 3" that the offline pass folds into "Speaker 1", "Speaker 3" disappears and the next new voice is "Speaker 6".
- The last stretch before the app quits keeps its live names unless `AudioRecorder` calls `TranscribingChunkHandler.finishStretches()` when it stops or pauses.
- Each stretch is labelled on its own. A person who comes back in a later stretch is linked through the live names only.
- Two people talking at once get one name for the row. Overlap is most of the diarization error.
- On the mic, the first voice heard is "Me". If someone else speaks first, they are "Me". Mic names and system audio names are separate, and names start over when the app restarts.
- On the meeting, 4% to 8% of rows had no speaker, because the diarizer found no voice under them. They print as "Unknown speaker".

### 2026-11-29: The offline diarizer lets go of its models after each stretch

On this Mac, the 10-minute chunked run peaked at 1,177 MB physical footprint with relabelling and 356 MB without it. The offline models load in under a second, and a stretch closes at most every 10 minutes, so `FluidOfflineDiarizer` drops its models after each call instead of holding that memory on an 8 GB Mac. A live test checks that a second call does not add a second copy.

### 2026-11-29: No text from audio with sound stays pending

bench/ saw v3 return empty text for chunks with speech. Saving nothing would have marked that audio done, and it would never be transcribed. Now, if the engine returns no text for a chunk whose root mean square level is above 0.01 (about -40 dB), the pipeline saves no row, logs it, counts it as `emptyWithSound`, and leaves the audio segment pending, so `recall transcribe --pending` tries it again. Real silence still gets one empty row that marks the segment done. We saw it work on real audio: with v3 in 15-second chunks, 1 chunk of the meeting and 4 of the LibriSpeech clip came back empty with sound, and the pipeline counted them and saved nothing for them.

The pipeline does not retry it in the same session, because the same model on the same audio gives the same answer. It is a warning, not a failure, because music or noise with no words also lands here. The cost: such audio stays pending and is tried again on every `--pending` run. Settling it for good needs an attempt counter, which needs a schema column, and schema version 4 is reserved for meaning search. A voice activity check would be the better test than loudness; that adds a model.

### 2026-11-29: Pending means "no transcript row points at the audio"

`recall transcribe --pending` and the catch-up find audio segments that no `transcript_segments` row references. That needs no schema change. Silence gets one row with empty text so it counts as done, and the readers skip empty rows. A live chunk whose segment already has a row in that time range is not transcribed twice.

### 2026-11-29: A short queue per stream, overflow waits on disk

Each stream keeps at most 4 chunks (2 minutes) in memory. When the queue is full, a chunk whose audio is already saved is not held: it stays pending and the worker transcribes it from the encrypted file once it has caught up. A chunk with no saved audio makes the recorder wait for room. Either way nothing is dropped. Live chunks always go before catch-up work.

### 2026-11-29: Spoken card numbers are masked, with known gaps

Transcripts go through the same `Redactor` as screen text, so "4242 4242 4242 4242" and "my password is hunter2" are masked when the engine writes them that way. Parakeet usually writes digits, but people also read a card out digit by digit, so a run of 13 or more spoken digit words ("four two four two ...") is turned into numerals and checked with the card rule. Not covered: numbers said in pairs ("forty two forty two"), passwords spelled letter by letter, and anything the engine mishears.

### 2026-11-29: CoreML's messages are kept off the transcript

CoreML printed "E5RT encountered an STL exception" onto standard output during each run, with no line break, so it glued itself to the first transcript line and broke `--json`. The model never gave wrong text because of it; on our clips the scores matched bench/. `recall transcribe` now points standard output at standard error while models run and prints the transcript after.

## Milestone 2: Visual record

### 2026-11-29: The plain video never touches the disk

The brief allowed a plaintext segment in a 0700 temp folder for up to 5 minutes. We did better: `SegmentEncoder` sets AVAssetWriter's `outputFileTypeProfile` to `mpeg4AppleHLS` and gives it a delegate, so the writer hands over fragmented MP4 pieces in memory instead of writing a file. At the end of a segment the joined bytes go straight into `EncryptedFileStore.write(_:kind:startedAt:fileExtension:)`. While a 10-minute live spike ran, `lsof` on the process showed no open file besides the throwaway `recall.db` files, and a test checks that the data folder holds only the database and `.mp4.enc` files. The decrypted file for reading a frame is the one plaintext file, 0600 in a 0700 folder, deleted before `FrameReader.image(of:)` returns. A fragmented MP4 joined back together plays in AVFoundation, and AVAssetImageGenerator finds exact frames in it (a test round-trips one).

The cost: a crash loses the open segment, up to 5 minutes of video, and the segment sits in memory. At the busy heavy rate measured below (155 MB an hour) a 5-minute segment is about 13 MB per display; the worst case at the frame cap is about 38 MB. We kept 5-minute segments because shorter ones make more files and more key frames for the same video.

### 2026-11-29: Spike results, measured before writing the README

Screen Recording turned out to be available both to binaries started from this Mac's shell and to `Recall.app` itself, so the spike ran on the real screen. `recall visual spike` writes into a new folder under `$TMPDIR` with an in-memory key (no Keychain item), prints numbers only, and deletes the folder. Release build, M5 Max, 4112 x 2658 main display, 10 minutes per run:

| Run | Seen | Kept | Bytes per kept frame | Disk per hour | CPU average | CPU peak (1 s) | Energy |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Heavy (1.0, 1 fps), real, busy | 603 | 442 | 58 KB | 155 MB | 2.07% | 9.0% | 36 mW |
| Heavy (1.0, 1 fps), real, nearly idle | 611 | 2 | 344 KB | 4 MB | 1.64% | 7.6% | 57 mW |
| Light (0.5, 0.5 fps), real, busy | 304 | 293 | 28 KB | 49 MB | 1.39% | 9.9% | 19 mW |
| Light (0.5, 0.5 fps), real, light use | 307 | 21 | 38 KB | 5 MB | 1.06% | 7.1% | 38 mW |
| Heavy, synthetic | 600 | 199 | 125 KB | 149 MB | 0.38% | n/a | n/a |
| Light, synthetic | 300 | 149 | 77 KB | 69 MB | 0.06% | n/a | n/a |

CPU is user plus system time of the recorder process from `getrusage`, sampled each second; energy is `ri_energy_nj` from `proc_pid_rusage`. Neither needs sudo. Neither counts WindowServer's share of the capture. The synthetic runs feed `SyntheticScreen` (13-point text: typing, scrolling, idle with a blinking cursor, page switches) through the same recorder with made-up timestamps, and subtract the time spent drawing it. They show encoder cost and bytes, not ScreenCaptureKit's cost. A first frame of a segment is a key frame and costs the most, which is why the nearly idle run shows 344 KB per frame. Most of the live CPU is receiving one frame a second from ScreenCaptureKit and shrinking it; encoding runs on the media engine.

We did not change the tier defaults. A busy heavy day of 8 hours is about 1.2 GB and 14 days about 17 GB, which fits a 64 GB Mac's disk. The light tier at half resolution and 0.5 fps wrote about a third of the bytes of the heavy tier when busy and used a little less CPU, because most of the CPU goes to receiving frames, not encoding them. Energy varied between runs (19 to 57 mW) more than between tiers, so treat it as "tens of milliwatts". These light numbers come from this Mac, not the 8 GB Air.

### 2026-11-29: Change threshold: 0.1% of 160 x 90 blocks, 12 levels

`LumaThumbnail` shrinks the brightness plane to 160 x 90 with `vImageScale_Planar8`, which averages each block, so a changed word moves its block even when no single sample lands on it. A block counts as changed above 12 of 255 levels, and a frame is kept when 0.1% of blocks (14) changed since the last *kept* frame. Comparing with the last kept frame lets slow typing add up until it crosses the line. In the synthetic run a 2-pixel cursor never moved a block past 12 levels, typing six characters a second was kept every few seconds, and every scrolled or switched page was kept. In the busy live run 70 frames were unchanged, 12 changed under 0.02% (cursor or clock sized) and 57 under 0.1%. We kept 0.1%: dropping it to 0.02% would add those 57 small changes, about 13% more frames, mostly a few words at a time that the next kept frame shows anyway.

### 2026-11-29: Encoder settings

HEVC, quality 0.6, a key frame at least every 30 seconds, no frame reordering. 0.6 keeps 13-point text readable in the frames we read back. A 30-second key frame interval caps how much video one lookup decodes. The pointer is not captured, because every mouse move would count as a change. When the encoder is still busy, `append` waits up to a second instead of dropping the frame; a test that fed frames faster than real time lost frames before that change.

### 2026-11-29: The capture filter lists the apps to include

`SCContentFilter(display:including:exceptingWindows:)` with every app except the excluded ones and Recall itself, minus windows whose title marks them as private. A list of apps to leave out would record an app launched after the filter was built, until the next update. With an include list a new app is missing from the video instead, which is the safe mistake. The filter is rebuilt when an app launches or quits, and every 2 seconds for new private windows, and swapped with `updateContentFilter` only when the plan changed. `CaptureFilterPlan.make` is a plain function so the rules are tested in CI. `recall visual check-exclusion` proved the mechanism on the real screen: a magenta window from the command's own process covered 4.65% of an unfiltered screenshot and 0.00% of one taken through Recall's filter, which leaves out its own process the same way it leaves out a password manager.

### 2026-11-29: The frame path checks the front window itself, with the text path's rule

The filter cannot see URLs, so a blocked site needs another check. The brief suggested reusing the screen text tick's decision. That decision can be 2 seconds old, which is two frames on the heavy tier. Instead the rule moved into `ScreenPrivacy.reason` in RecallScreen, `CapturePipeline` calls it (the only edit to that file), and `AccessibilityFrontWindowCheck` asks it for each frame that would be kept, reading the front app, the window title and, for browsers, the address. It reads no page text, so it costs a few milliseconds. Without Accessibility, every browser is blocked and other apps pass, the same fail-closed rule as the text path. In the busy live run it dropped 22 frames.

### 2026-11-29: Pause throws the open segment away; quit and text-only save it

Pausing is what you do right before something private, so the minutes before it may be private too. Quitting and turning the visual record off are not privacy actions, so the open segment is saved. Call mode does not change the video; it is about audio.

### 2026-11-29: Range delete and retention

`RecentDeleter` from the shared contracts already deletes overlapping segments whole with their frames and files; we kept that and added a test with a real encrypted file. Re-encoding the part of a segment outside the range would mean decrypting, decoding and re-encoding up to 5 minutes, for a delete that is about seconds of extra video. `VideoRetention.purgeVideo(olderThan:)` deletes segments that *ended* before the cutoff, so a segment still running at the cutoff stays until it is fully old. `FrameRecorder.purgeVideo(olderThan:)` forwards to it for the retention job. A delete from the CLI cannot reach the segment still in memory in the app; pausing first throws it away.

### 2026-11-29: A frame links to the moment that started up to 2 seconds after it

`frames.moment_rowid` is `MomentStore.rowID(atOrBefore: capturedAt + 2 s)`. Screen text is read every 2 seconds, so the moment describing a frame is often saved a second after the pixels. There is no upper limit on how old the moment can be, because unchanged text means that moment is still what is on screen. Rows are written when the segment closes, so the moments already exist.

### 2026-11-29: No OCR blur for now

`recall visual spike --synthetic --ocr` timed Vision's text recognition on 4112 x 2658 synthetic frames: 77 ms per frame in fast mode and 324 ms in accurate mode, against 3.3 ms for everything else the recorder does per frame. At the heavy cap that is up to 8% or 32% of a core, before drawing the blur, and fast mode misreads enough characters that the redactor would miss secrets. Not cheap, so not adopted. Follow-up: run accurate OCR only on frames whose screen text moment was redacted, which the text path already knows.

### 2026-11-29: `recall frame` takes the time `recall search` prints

The brief said not to edit `recall search`. A hit already prints `yyyy-MM-dd HH:mm:ss`, so `recall frame --at` accepts exactly that, plus `10m` style times, and `--moment <id>` for a moment's linked frames. We did not add `--for-search`; copying the time is one step and keeps search in one place.

## Milestone 2: Meaning search

### 2026-11-29: One embedding model per tier, picked by a labelled test

I wrote 40 short screen-text passages and 20 questions a person might type, each with the passage it should find (`Tests/RecallKitTests/MeaningSearchSamples.swift`). Most questions share no word with their passage, on purpose. Speed is texts of 500 characters per second in batches of 16, and memory is the process's physical footprint after the run. Everything ran on this M5 Max with 64 GB, on the CPU unless the row says GPU.

| Model | Licence | Download | Recall@1 | Recall@5 | Texts/s | Memory |
|---|---|---|---|---|---|---|
| Keyword only (FTS5, every word must match) | | | 0/20 | 0/20 | | |
| Apple `NLEmbedding.sentenceEmbedding` | built in | none | 5/20 | 10/20 | 35 | 24 MB |
| Apple `NLContextualEmbedding`, mean of tokens | built in | none | 6/20 | 13/20 | 65 | 36 MB |
| minishlab/potion-base-8M (Model2Vec) | MIT | 31 MB | 18/20 | 19/20 | 2,852 | 46 MB |
| sentence-transformers/all-MiniLM-L6-v2 | Apache 2.0 | 91 MB | 18/20 | 20/20 | 47 | 603 MB |
| BAAI/bge-small-en-v1.5 | MIT | 134 MB | 19/20 | 20/20 | 31 | 584 MB |
| BAAI/bge-small-en-v1.5 on the GPU | MIT | 134 MB | 19/20 | 20/20 | 97 | 3,435 MB |
| BAAI/bge-base-en-v1.5 | MIT | 438 MB | 20/20 | 20/20 | 21 | 947 MB |
| nomic-ai/nomic-embed-text-v1.5 | Apache 2.0 | 547 MB | 18/20 | 19/20 | 14 | 1,241 MB |

Three more did not make the table. google/embeddinggemma-300m needs a Hugging Face account to accept the Gemma licence, which breaks the "no account" rule. Qwen/Qwen3-Embedding-0.6B (Apache 2.0) ships BF16 weights, which swift-embeddings 0.1.1 cannot load. Snowflake/snowflake-arctic-embed-s and sentence-transformers/static-retrieval-mrl-en-v1 failed to load in the library too.

- **Light tier (8 GB Macs): potion-base-8M.** It matched MiniLM at recall@1, uses 46 MB instead of 600, and embeds 60 times faster. That is 2,852 texts a second on this Mac. I have not measured it on the 8 GB Air. It averages fixed token vectors instead of running a network, so it is weaker on harder questions than a transformer. That is the trade an 8 GB Mac needs.
- **Heavy tier: bge-small-en-v1.5.** bge-base found one more passage in 20, but its vectors are twice as long, which doubles the database growth and the search time, and it indexes a third slower. One question in twenty on a small test is not worth that. On a 64 GB Mac, the 584 MB bge-small needs is fine.
- **Apple's built-in models lost clearly.** They need no download, which I wanted, but 5 and 6 out of 20 is not good enough to be the default.
- Both picks run on the CPU. The GPU made bge-small three times faster, but the process held 3.4 GB, which is a lot for a job that runs all day in the background.

The real-model numbers come from a scratch harness, not the repo. `RECALL_LIVE_EMBEDDINGS=1 swift test --filter LiveMeaningSearch` repeats the measurement for the two picks through the real indexer and `SearchService`. On this Mac it gave potion 18/20 and 19/20, bge-small 19/20 and 20/20, keyword 0/20, and hybrid the same as meaning.

### 2026-11-29: Models run through swift-embeddings, on CoreML's MLTensor

[swift-embeddings](https://github.com/jkrukowski/swift-embeddings) (MIT) loads the original safetensors files from Hugging Face and runs BERT, Model2Vec and other models on `MLTensor`. Nothing has to be converted to a `.mlpackage`, and we do not host any model ourselves. The other routes were worse for this project. Converting to CoreML needs Python, PyTorch and coremltools, plus a place to host the result. A llama.cpp binding means a large binary framework and a C API for a beginner to read. The cost: `MLTensor` needs macOS 15, so on macOS 14 `EmbeddingEngines` returns nil and search stays keyword only. The library also pulls in swift-transformers and a few smaller packages at build time. They build from source, and CI downloads no model.

swift-transformers ships a resource bundle with fallback tokenizer settings, used only when a model has no `tokenizer_config.json`. `scripts/build-app.sh` does not copy that bundle into the app, so both catalog models pin a `tokenizer_config.json` and a test checks that.

### 2026-11-29: Models are pinned to a commit and checked by SHA-256

Each model downloads from `huggingface.co/<repo>/resolve/<commit>/<file>`, with an ephemeral `URLSession`, so no Hugging Face token, cookie or account goes along. The commit is fixed, and every file must match the SHA-256 written in `EmbeddingModel+Catalog.swift`, so a new upload or a broken download cannot change what runs. Files land in a hidden folder that is renamed into place only when all of them pass, and each download gets its own hidden folder, so the app and `recall index run` can download at the same time. We found that race in the live tests. Models live in `~/Library/Application Support/Recall/models`, not in the data folder: they hold nothing private, and deleting your history should not mean downloading them again. `RECALL_MODELS_DIR` moves them.

`recall search` never downloads. It uses the model only if it is already on disk, so a search is never stuck behind 134 MB. The app's indexer and `recall index run` download it.

### 2026-11-29: Vectors are BLOBs in plain tables, searched by brute force in Swift

sqlite-vec does work with our SQLCipher build. I compiled its single C file into a C target against the SQLCipher.swift 4.20.0 framework, defined `SQLITE_CORE`, registered `sqlite3_vec_init` with `sqlite3_auto_extension`, and ran it. `vec_version()` answered v0.1.9 next to SQLCipher 4.20.0 community. KNN queries on a `vec0` table returned the same top results as brute force, and the file on disk started with random bytes instead of "SQLite format 3". The C target needed `-fno-modules`, because `#include <SQLCipher/sqlite3.h>` otherwise imports the framework's Objective-C umbrella header.

Then I timed 100,000 random 384-number vectors in one encrypted file:

| Method | Time per query |
|---|---|
| sqlite-vec `vec0` KNN | 206 to 214 ms |
| plain table, sqlite-vec `vec_distance_cosine` | 275 to 280 ms |
| plain table, read each BLOB, `vDSP_dotpr` in Swift | 247 to 248 ms |
| every vector already in memory, one `cblas_sgemv` | 7 to 10 ms |

Most of the time goes to SQLCipher decrypting pages, and sqlite-vec cannot skip that. For 15% we would vendor a 10,000-line C file a beginner cannot review, add an unsafe compiler flag, and give up `ON DELETE CASCADE`, because a virtual table cannot hold a foreign key. Filters by app and time would also need sqlite-vec's metadata columns instead of a plain `JOIN`. So vectors live in `moment_embeddings` and `transcript_embeddings`, and `MeaningSearch` reads them one at a time and compares them with Accelerate. The vectors are inside the SQLCipher file, so they are encrypted at rest like everything else.

Vectors are stored as 16-bit floats, half the size of 32-bit ones. The live test, which stores 16-bit vectors, got the same recall as the scratch harness, which kept 32-bit ones. `VectorBlob.decode` uses Accelerate's converter. With a plain Swift loop, a debug build took 926 ms for 100,000 vectors; with the converter it takes 297 to 299 ms (`RECALL_LIVE_BENCH=1 swift test --filter liveBruteForce`). If history grows far past that, the next step is keeping recent vectors in memory, which the table above says is 30 times faster.

### 2026-11-29: The database deletes vectors, not Swift code

A foreign key with `ON DELETE CASCADE` deletes a moment's or a segment's vectors with it, so `RecentDeleter`, retention and anything later all leave no vector behind without knowing vectors exist. A test runs `RecentDeleter.deleteLast` and counts vectors. A trigger deletes a row's vectors when its text, window title or speaker changes, so the indexer sees a grown moment as new. Because the model runs outside the lock, a moment can grow while it is being embedded, so `EmbeddingStore.save` checks, in the same transaction, that the text is still what was embedded, and saves nothing if it is not.

### 2026-11-29: Rows wait one minute before they are embedded

Milestone 1 updates the last moment in place while a chat reply streams in, every two seconds. Embedding each version would waste the model on text that is about to change, and the trigger would throw the vectors away anyway. So the indexer only takes rows whose last change was over 60 seconds ago (`EmbeddingIndexer.settleDelay`). `recall index status` counts those rows as waiting.

### 2026-11-29: Chunks of 1,200 characters with the app and title in front

bge-small reads up to 512 tokens, and 1,200 characters of screen text is about 300, which leaves room. Chunks overlap by 200 characters and start at a word, so a sentence cut at a border is whole in one of them. A row gets at most 16 chunks, about 17,000 characters. A page can hold 50,000 characters, and embedding all of it would cost as much as 40 ordinary moments. Keyword search still covers the rest. Every moment chunk starts with "App | Window title", so "the spreadsheet in Numbers" can match a chunk that never says Numbers.

### 2026-11-29: Hybrid search fuses ranks with reciprocal rank fusion

Keyword search scores with bm25 and meaning search with cosine similarity, and the two numbers cannot be added. Reciprocal rank fusion only uses each row's place in each list: the score is the sum of 1 / (60 + rank). A row near the top of both lists wins. It needs no weights to tune, and we have no data to tune them on. Each search fetches three times the limit, so a row ranked fifth in both lists can still make the cut. When a row is found by both, the result keeps the keyword snippet, because it highlights the matching words.

### 2026-11-29: Search defaults to hybrid and falls back to keyword with one line

With no model on disk, a default search runs as keyword and prints "Keyword search only." with the reason, instead of failing. `--mode meaning` without a model is an error, because the user asked for something we cannot do. With `--json` the note goes to standard error, so the output always parses. `--app` leaves audio out and `--speaker` leaves screen text out, because transcripts have no app and moments have no speaker.

### 2026-11-29: The indexer runs while recording is paused, but not on low battery

Pausing means "do not record", and the indexer records nothing. It only reads rows that are already saved. It does wait while the Mac runs on battery below 30% (`BatteryCheck`, which reads IOKit's power source info), because the rows can wait for the charger. It runs at background priority, takes 16 rows per round so each write holds the database lock briefly, and sleeps 30 seconds when nothing is waiting.

### 2026-11-29: Small edits to shared files

These were needed and are kept small: `RecallDatabase` gained the `embeddings` store; `Statement` gained `bind(Data)` and `data(at:)` for BLOBs; `TranscriptStore` made `database`, `columns` and `record(from:)` internal so the lookup by IDs and the pending query can reuse them; `SchemaTests` now expects `Schema.latestVersion` instead of 3; `RecallCommand` became an `AsyncParsableCommand` so `search` and `index run` can await the model; `AppDelegate.makeSources` adds `EmbeddingIndexer.live(context:)` after `LocalServer`.

## Milestone 2: Menu bar controls

### 2026-11-29: State, menu and icon are plain values

`MenuState`, `MenuModel` and `StatusIconModel` hold no AppKit types. AppKit menus and status items need a running app and a window server, which CI does not have. With plain values, a test checks "paused means a Resume item and a pause icon" in a few lines, and `StatusItemController` stays a thin drawing layer.

### 2026-11-29: Icons differ by shape, not only color

Recording is `record.circle`, paused is `pause.circle`, locked is `lock.circle`, needs permission is `exclamationmark.triangle`, error is `xmark.octagon` and starting is `clock.arrow.circlepath`. They are template images, so macOS tints them for a light or dark menu bar, and someone who cannot tell red from green can still tell them apart. Call mode adds a small `phone.fill` next to the main symbol instead of changing it, so both facts show at once.

### 2026-11-29: Hot keys use Carbon's RegisterEventHotKey

The other choice was an `NSEvent` global monitor. It needs the Accessibility permission (we have it) and it sees every key pressed in every app. `RegisterEventHotKey` needs no permission and macOS hands us only our own shortcut. Carbon is old, but the call registers without an error on macOS 26.5 (checked on this Mac) and is what menu bar apps use for global shortcuts. The default, Control-Option-Command-R, uses three modifiers, which few apps claim. Call mode gets Control-Option-Command-C. Both can be changed or turned off in `config.json` under `hotKeys`, and a typo there is an error like any other setting.

### 2026-11-29: The lock screen pauses everything, including audio

While the screen is locked, the screensaver runs or another user is active, screen text, the microphone, system audio and the visual record all pause. Nobody is at the Mac, so the microphone would record the room, and a call on a locked Mac is rare. The pause lives in the app's memory (`AwayGate`), not in `control.json`, so unlocking resumes only if you had not paused yourself. Lock and screensaver come from the distributed notifications `com.apple.screenIsLocked`, `com.apple.screenIsUnlocked`, `com.apple.screensaver.didstart` and `com.apple.screensaver.didstop`. Apple does not document them, but macOS has posted them for many years and there is no public API for "the screen is locked". If they ever stop, Recall keeps recording while the screen is locked, as milestone 1 did, and the microphone keeps listening too.

### 2026-11-29: Sleep stops the sources and wake starts them again

macOS can cut off an audio engine or a screen stream during sleep. Stopping every source before sleep and starting it on wake means each recorder opens fresh instead of each one handling a broken stream. Starts and stops queue behind each other, so a quick sleep and wake cannot start a source that is still stopping.

### 2026-11-29: Timers compare clock times

The housekeeping timer fires every 5 seconds and asks "is a timed pause over?" and "is retention due?" by comparing dates. `Timer` does not replay missed fires after sleep, and even if it did, each check would find the work already done. So a Mac that sleeps through the end of a timed pause resumes once, on the first check after wake.

### 2026-11-29: A timed pause is kept in memory only

"Pause for 15 minutes" writes `paused: true` to `control.json` and remembers the end time in the app. If Recall quits before then, it starts paused next time. Recording when you did not expect it is worse than a gap. A pause or resume you choose yourself, in the menu or with `recall resume`, cancels the timed resume.

### 2026-11-29: Retention deletes only segments that ended before the cutoff

The stores delete every segment that starts before the end of a range. A 5-minute segment that started 30 days and 1 minute ago would go, though most of it is still inside the 30 days. `RetentionJob` first finds the earliest segment that still ends after the cutoff and stops the delete at its start. The visual record work has no purge function on this branch yet, so the job deletes video through `VideoStore` itself; if that work adds one, the job can call it instead. Text is never deleted, as `RetentionPolicy` says. Empty day folders are removed with their last file. The job runs at launch and every 6 hours, which keeps nothing more than a few hours past its limit.

### 2026-11-29: The menu deletes through RecentDeleter after a confirmation

Each "Delete last N minutes…" item shows an alert first, because deleting cannot be undone, then a second alert with `DeletionReport.summary`. It uses the same `RecentDeleter` as `recall delete`, so the CLI, the menu and the server delete the same rows and files.

## Milestone 2: Server and MCP

### 2026-11-29: Network framework and a small HTTP parser, no web library

The server needs six GET and POST endpoints for one local client at a time. Hummingbird would bring swift-nio and about ten other packages; swift-nio alone is a large, callback-heavy API. Apple's Network framework ships with macOS, binds to one address with one setting (`requiredLocalEndpoint`), and reports a busy port as `EADDRINUSE`. The price is our own parser, which stays small because it refuses everything a local API does not need: chunked bodies, keep-alive, bodies over 64 KiB, headers over 16 KiB. One request per connection means a beginner can read the whole request path in two files.

### 2026-11-29: A hand-written MCP server instead of the official Swift SDK

We looked at modelcontextprotocol/swift-sdk 0.12.1. It is still before 1.0, and its Package.swift pulls in swift-system, swift-log, mattt/eventsource, swift-nio and swift-docc-plugin, the last one from a branch rather than a version. SwiftPM fetches all of them even when we would use only stdio. Recall uses four MCP methods: `initialize`, `ping`, `tools/list` and `tools/call`. They fit in about 300 lines across `MCPServer`, `MCPTools` and `JSONValue`, with no new dependency, and the stdio transport is a 10-line loop. If MCP grows features we need, such as resources or progress, the SDK is the place to look again.

### 2026-11-29: The token is a 0600 file, not a Keychain item

`<data folder>/server-token` holds 32 random bytes as hex. MCP clients, curl and scripts can read a file; a Keychain item would mean a password prompt for every program that is not signed like Recall. A program that can read files as you can also ask the Keychain as you, so the file adds no real exposure, and the data folder is already 0700. The file is created 0600 under a hidden name and renamed into place, so it is never readable by others, even for an instant. The server reads it on each request, so `recall server rotate-token` locks out the old token at once without restarting anything.

### 2026-11-29: The server is off by default

While the server runs, any program on this Mac that can read the token file can read your history. That is a choice you should make on purpose, so `server.enabled` defaults to false and turning it on means editing `config.json` and reopening Recall. `recall mcp` does not depend on it: Claude Code and Claude Desktop start their own `recall mcp` process. The menu bar controls area owns the menu, so a menu switch for the server is left to it; `LocalServer` already reports its state as a status line.

### 2026-11-29: Host, Origin and token checks on every request

Binding to 127.0.0.1 keeps other machines out, but a web page in your browser runs on this Mac. Three checks close that gap. A page can make its own domain resolve to 127.0.0.1 (DNS rebinding); the browser then sends that domain as Host, so the server only accepts `127.0.0.1:<port>` and `localhost:<port>`. Any request with an Origin header comes from a page, and it is refused unless `server.allowedOrigins` lists it; there are no CORS headers unless you add an origin. Every endpoint except health needs the token, compared in constant time. Health answers without a token so a client can check the port, and it only says `{"status": "ok"}`.

### 2026-11-29: Default port 3939, and a busy port is an error

Screenpipe uses 3030, so 3939 avoids a clash for people who run both. When the port is taken, the server does not try the next one: clients have the port in their settings, and a server on a surprise port would look broken to them. Instead the status line says "Port 3939 on 127.0.0.1 is already in use by another program" and how to change it. Ports below 1024 are rejected in `config.json` because they need root.

### 2026-11-29: Keyword search behind SearchProviding until meaning search merges

Superseded at integration: the app, `recall server run` and `recall mcp` pass `ServiceSearch`, which runs `SearchService`. `KeywordSearch` is left for the server tests. See "Milestone 2: Integration".

`/v1/search` and the `search` tool call a `SearchProviding`. Today that is `KeywordSearch`, which uses the existing FTS5 search of `MomentStore` and `TranscriptStore`. The meaning search work is building a `SearchService` on a sibling branch. After both merge, it conforms to `SearchProviding` (adding `meaning` to `supportedModes`) and the app passes it to `LocalServer(context:control:searcher:)`; the REST and MCP code stays the same. Until then `mode=meaning` is a 400 that says it is not available yet. Screen and audio hits take turns in the results, because the two indexes score separately and their scores cannot be compared.

### 2026-11-29: Limits are capped, unknown parameters are errors

`limit` above the maximum (100 for search, 1000 for the timeline, 2000 for transcripts) is lowered to the maximum, so a client asking for "everything" still gets an answer. An unknown parameter like `lmit` is a 400, because silently ignoring it would return results the caller did not ask for. Screen text in the timeline is cut to 2,000 characters per moment, marked with `"truncated": true`. `nextSince` is the start of the first entry left out; entries that start at that exact second come back again on the next page. The timeline goes newest first instead, because an assistant asking what you are doing now needs the present, not the start of the hour. Its `nextUntil` is the second after the start of the first entry left out, so entries in that second can come back again, but none is skipped. An entry that started before `since` and runs into the range counts as starting at `since`, so `nextUntil` never falls before `since`.

### 2026-11-29: MCP tools only read

The MCP tools are search, get_timeline, get_transcript and get_digest. There is no pause or delete tool: an assistant may read your history when you let it, but changing what Recall records stays with you, through the menu, the CLI or `POST /v1/control` with the token.

### 2026-11-29: MCP over HTTP answers with plain JSON

`POST /mcp` uses the same token and checks as the REST API and answers each message with `application/json`, which Streamable HTTP allows. We skipped server-sent events and sessions because no tool sends progress or server-to-client requests. `GET /mcp` is a 405. Stdio stays the main way in, since that is what Claude Desktop launches.

### 2026-11-29: The CLI commands never create a database

`recall server run` and `recall mcp` open the database with `openExisting`. On a Mac that never recorded they say "No recordings yet" (on standard error for `recall mcp`, because standard output belongs to the MCP client) instead of creating a folder, a file and a Keychain key.

## Milestone 2: Search page

### 2026-11-29: A local web page, not a SwiftUI window

Issue #6 asked for a decision first. A page served by the existing localhost server reuses its token, Host and Origin checks and every query it already has, works the same from `recall ui --serve` and from the app, and needs no new window code in the menu bar app. The cost is a browser tab instead of a native window, and the page has to defend against the browser itself, which the entries below cover.

### 2026-11-29: One-time tickets in the address, the token in sessionStorage

A browser cannot send an `Authorization` header when it opens a page, so the page has to get the token another way. Putting the token in the address, even after `#` where it never reaches the server, would put it in the browser's history file, and Chrome and Safari can sync history to their clouds. So `recall ui` asks the server for a ticket (`POST /v1/ui/ticket`, with the token) and opens `/ui/#ticket=<ticket>`. The page trades the ticket once for the token (`POST /v1/ui/session`), removes it from the address bar and keeps the token in sessionStorage, which lives only as long as that tab. A ticket is 256 random bits, works once and expires after two minutes; at most 20 wait at a time. History then holds only a dead ticket. In the app and with `--serve`, the ticket comes straight from `HTTPServer.searchPageURL()`. The browser is opened with `NSWorkspace`, not `open <url>`, so the link never shows in a process list.

### 2026-11-29: The page's own files need no token

`/ui/` and its CSS and JavaScript are served without a token, because the browser cannot send one when it loads a page. They are the same bytes for everyone and hold no captured data; a test fetches each one and checks that seeded text is not in it. Everything with data is behind the token, including frames.

### 2026-11-29: The server's own origin is allowed

Browsers send `Origin` on a POST even to the same site, so the ticket trade would hit the "requests from web pages are refused" rule. The guard now also accepts an `Origin` of exactly `http://` plus the request's `Host`, which has already been checked to be `127.0.0.1:<port>` or `localhost:<port>`. A page on any other site, or a DNS rebinding page, has another origin and is still refused. Only this server's own files can run on its origin.

### 2026-11-29: Nothing from outside, and a strict policy on every response

No fonts, CDN scripts or analytics: the page uses system fonts and plain JavaScript modules, and a test fails if any file contains `://`. Every response, JSON included, carries `Content-Security-Policy: default-src 'none'; script-src 'self'; style-src 'self'; img-src blob: 'self'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'`, plus `nosniff`, `no-referrer`, `no-store` and `Cross-Origin-Resource-Policy: same-origin`. Putting them on every response is simpler than deciding which responses are "page" responses, and they cost nothing on JSON.

### 2026-11-29: Captured text only ever goes in as text

Screen text can contain `<script>` or `"><img onerror=...>`. The page builds every element with `document.createElement` and puts data in with `textContent` or as a text child; match marks come from splitting the snippet on `**` and wrapping the odd pieces in `<mark>`. Only `http:` and `https:` addresses become links. A test greps every page file for `innerHTML`, `outerHTML`, `insertAdjacentHTML`, `document.write`, `eval(` and friends, and for inline scripts, styles or event handlers, which the policy above would block anyway. The server never builds HTML from data, only JSON.

### 2026-11-29: Frames are decrypted per request and sent as JPEG

`GET /v1/frame` reuses `FrameReader`: the segment is decrypted into a 0600 file in a 0700 temporary folder, one frame is read with `AVAssetImageGenerator`, and the file is deleted before the answer goes out. Nothing is cached, on disk or in memory, and `no-store` keeps the browser from caching it either. JPEG at quality 0.85 keeps screen text readable at a fraction of PNG's size. The page fetches frames with the token header and shows them through `blob:` URLs, because a plain `<img src>` cannot send the header and a token in the query string would end up in logs. `at=` only answers with a frame within 10 minutes of the time, so an hour with no video never shows a picture from another day. The cost is one decrypt of a 5-minute file per frame, so the slider waits until it stops moving.

### 2026-11-29: The page's files ship in a resource bundle we look up ourselves

The HTML, CSS and JavaScript stay plain files in `Sources/RecallServer/SearchPage/`, so they can be read and edited as files, instead of Swift strings. SwiftPM copies them into `Recall_RecallServer.bundle`. Its generated `Bundle.module` only looks at `Recall.app/<name>.bundle` (a file at the app's top level breaks the signature) or in this checkout's `.build`, and stops the program when both are missing, so `SearchPageFiles` looks in the three places we know instead. `scripts/build-app.sh` copies the bundle into `Contents/Resources`, lists it as a known bundle, and stops if it is missing.

## Milestone 2: Install and start at login

### 2026-11-28: Install into ~/Applications by default

`~/Applications` needs no administrator password, and macOS lists apps there in Launchpad and Spotlight like `/Applications`. `--prefix /Applications` is there for a Mac with several users. The CLI link goes to `~/.local/bin`, which the README already used, instead of `/usr/local/bin`, which needs sudo on a fresh Mac.

### 2026-11-28: The scripts find the app by path and quit it by process ID

`osascript -e 'tell application id "io.github.harsha0912.recall" to quit'` would quit every Recall with that bundle ID, including one running from `build/` or another worktree. So `app-process.sh` matches the process by the full path of its binary and asks that one process to quit with `NSRunningApplication.terminate`. That runs `applicationShouldTerminate`, so the sources stop and finish their files. After 15 seconds it sends SIGTERM. On this Mac `install.sh --force` quit a copy running from a temporary folder without needing SIGTERM, and left the other two running copies alone.

### 2026-11-28: Upgrades replace the app in place and reopen it

Grants follow the bundle ID and the certificate, not the file, so a plain copy over the old app keeps them. install.sh copies to `Recall.app.new` first and swaps, so a failed copy never leaves half an app. When it had to quit a running copy it opens the new one again, passing `RECALL_DATA_DIR` along with `open --env`, because `open` does not hand the shell's environment to the app.

### 2026-11-28: `recall login-item` works from the bundled CLI

`SMAppService.mainApp` registers the app bundle that the calling program is inside. We tested it on macOS 26 with an installed copy in a temporary folder: `recall login-item enable` from that copy's `Contents/MacOS/recall` added that copy's Recall.app to the login items (`sfltool dumpbtm` showed its path), and `disable` removed it. A `recall` outside a bundle cannot do this. macOS answers `notFound` for an app that never registered too, so `SystemLoginItemService` reports `disabled` when the program runs from inside an `.app` and `notFound` otherwise.

### 2026-11-28: The wrapper lives in RecallKit, the menu item in RecallApp

The brief put `LoginItem` in RecallApp, but `recall login-item` needs it too, and the CLI cannot import the app. So the protocol, the real service and the on and off logic are in RecallKit, and only the AppKit menu item is in RecallApp. Turning it on twice does nothing, because macOS throws when you unregister an item that is not registered. When macOS answers "requires approval", it opens Login Items in System Settings right away.

### 2026-11-28: The onboarding window remembers skipped permissions in the data folder

It opens on the first launch, even when everything is granted, so everyone sees the privacy summary once. After that it opens only when a permission is missing that the user did not skip. Showing it whenever anything is missing would nag someone who never wants the microphone at every launch. The record is `onboarding.json` in the data folder, not UserDefaults, because UserDefaults belongs to the bundle ID and a test run with `RECALL_DATA_DIR` would change what the real app remembers.

### 2026-11-28: Quitting during onboarding is not a skip

Turning on Screen Recording makes macOS quit and reopen Recall. If quitting counted as "skip", the reopened app would not show the window and the microphone step would be lost. So only Skip, Start recording and the red close button save the record (`windowShouldClose` runs for the close button, not when the app quits). We checked: quitting the app with the window open left no `onboarding.json`, and the reopened app showed the window again.

### 2026-11-28: The window polls once a second and keeps the launch prompt as a fallback

macOS sends no event when a permission switch flips, so `OnboardingModel` calls `Permissions.current()` every second while the window is open and stops when it closes. Checking never shows a dialog. The app used to ask for Accessibility at every launch without it. It still does, but only when the onboarding window stays closed, so two dialogs never open at once.

### 2026-11-28: uninstall.sh keeps data unless told, and protects the real keys

It deletes history only after someone types `yes`, or with `--delete-data`. With no terminal to ask, it keeps everything. `RECALL_KEYCHAIN_SERVICE` names which Keychain items to delete so tests never touch the real ones. If only `RECALL_DATA_DIR` is set, it deletes that folder but keeps the keys, because the app uses one Keychain service for every data folder and those keys still unlock `~/Recall`. It prints `tccutil reset All` for the user to run instead of running it, because that also clears the grants of any other Recall build on the Mac.

### 2026-11-28: Script tests run inside swift test

The install and uninstall tests are Swift tests that run the scripts with `/bin/bash`, the old bash 3.2 every Mac has. CI runs them with no workflow change, and they catch bash 4 features that would fail on a stock Mac. Each test gets its own folder with HOME, the data folder, the install folder and a fake `security` command inside it. shellcheck runs when it is installed and is skipped otherwise, because CI must not download tools.

## Milestone 2: Integration

### 2026-11-29: SwiftPM resource bundles stay out of Recall.app

SwiftPM builds `swift-crypto_Crypto.bundle` (a privacy manifest) and `swift-transformers_Hub.bundle` (fallback tokenizer settings). The code SwiftPM generates looks for a bundle next to `Recall.app/Contents`, at the bundle root, then at the absolute `.build` path of the machine that built it, and stops the program when both are missing. A file at the bundle root breaks the code signature, so there is no good place to ship one.

Neither is read at run time. No swift-crypto code loads its bundle. swift-transformers reads its fallback only when a model's `tokenizer_config.json` has no `tokenizer_class`, and both pinned embedding models have one, pinned by SHA-256. To test it, I copied the signed Recall.app to a temp folder, moved both bundles out of `.build` so the absolute path failed too, and ran the copy with a throwaway data folder and Keychain service. The app indexed screen text and transcripts with bge-small-en-v1.5, transcribed system audio with FluidAudio Parakeet and diarized it, and `recall search` from the copied bundle ran hybrid and meaning searches. So `scripts/build-app.sh` ships no bundle and stops the build when a new one appears, so a person checks it before it ships.

### 2026-11-29: Every delete drops what the recorders hold in memory first

`CaptureSource.discardBuffered()` defaults to doing nothing. `AudioRecorder` drops its open chunks, the chunks waiting for transcription and the transcription workers' open stretches. `FrameRecorder` drops its open video segments. `ScreenTextSource` forgets the last snapshot, so the next tick saves a fresh moment. The menu's delete calls `LiveSources.discardBuffered()` and then `RecentDeleter`. `recall delete` runs in another process, so it writes `discardBuffersRequestedAt` into `control.json` and waits up to 3 seconds for the app to write the same time back as `buffersDiscardedAt` in `app-status.json`. Without an answer it deletes anyway and tells you to pause first. The server has no delete endpoint: MCP and REST only read, apart from pause and call mode.

### 2026-11-29: The offline speaker relabel pass runs on the heavy tier only

`TierDefaults.relabelsSpeakers` is off for light. The pass peaked at 1,177 MB on the M5 Max for a 10-minute stretch, against 356 MB without it. On an 8 GB Air that is too much for a background helper, and the live names are good enough to read. Nobody has measured the Air yet, so this is a guess on the safe side.

### 2026-11-29: The mic path is proven with a WAV file, not the microphone

Recall.app had no Microphone permission for most of the integration run, and nobody may click that dialog for it. When the permission later showed as granted, the app reported the mic as recording, but no clip or transcript from it was checked. `recordedAudioGoesFromTheMicPathToASearchableTranscript` feeds a recorded WAV file through a fake microphone input into the real `AudioRecorder`, chunker, encrypted saver and `TranscriptionPipeline`, with a scripted engine in place of Parakeet. It checks that the transcript row points at the saved audio segment and that FTS finds it. System audio, which uses the same recorder with a different input, was proven live in the app.

### 2026-11-29: A hidden video segment length for test runs

`RECALL_VIDEO_SEGMENT_SECONDS` shortens the 5-minute video segment, so a test run saves a segment in 30 seconds instead of 5 minutes. It is read only from the environment and not from `config.json`, because nobody should run short segments for real: each segment has a fixed cost in keyframes and rows.


## Milestone 2: Review fixes, capture and privacy

### 2026-11-29: Switch changes reach the sources one at a time

`LiveSources` used to start one task per `control.json` change. A resume that was still starting the microphone could finish after a newer pause and switch the visual record back on. Now every start, stop, switch change and discard waits for the one before it (`LiveSources.inOrder`), and a change reads `control.json` when its turn comes, so the newest switches always land last. The menu's delete goes through the same line.

### 2026-11-29: The audio recorder trusts the app about sleep

`AudioRecorder` had its own sleep observer, and the app also stops and starts every source around sleep. The wake notice arrived while the recorder was stopped, so its "asleep" flag stayed on and the microphone never came back. The app now creates the recorder with `watchesSleep: false`. A start always means awake, and a sleep notice from an earlier start is ignored. `recall audio record` still watches sleep itself, because nothing else does there. The status line says "off (Mac asleep)" while it is asleep.

### 2026-11-29: A cancel waits for the frame the encoder is working on

AVAssetWriter crashes when it is cancelled while an append waits for the encoder. `OpenSegment` now counts a running append or finish and cancels the encoder only after it returns. `FrameRecorder.discardBuffered()` also records the time of the delete, and frames captured at or before it are dropped even when they were already queued. A segment that was being finished when a delete or pause came is not saved. Tests use a fake encoder (`VideoSegmentEncoder`), so they encode no video.

### 2026-11-29: Locking the screen saves, only a pause you choose throws away

`RecordingState.isAway` is a new switch that lives in memory only. `AwayGate` sets it instead of `paused`. Recorders stop for both, but only `paused` throws away the open video segment, the open audio chunk and the audio waiting for transcription. Lock, screensaver, user switch and sleep save them like quit does. This replaces the part of "The lock screen pauses everything" that reused `paused`.

### 2026-11-29: Pause drops the audio still waiting for transcription

Before, pause dropped the open chunk but the transcription workers kept transcribing what they had queued, and a dropped chunk came back through the catch-up because its clip was still saved. The rule now matches video. Pause throws away everything not yet fully processed: the open video segment, the open audio chunk, and every saved chunk still waiting for transcription, in the recorder's queue, in the workers' queues, and those left on disk for the catch-up this session. Their clips and rows are deleted (`AudioSegmentStore.delete(id:)`, a small new method in RecallStorage), so the catch-up cannot find them. The chunk being transcribed at that moment finishes. Audio that was already transcribed stays. This replaces "Pause throws away buffered audio" above, whose wording promised the drop without doing it.

### 2026-11-29: The timed pause end lives in control.json

This replaces "A timed pause is kept in memory only". `RecordingState.pausedUntil` holds the end of "Pause for 15 minutes". Setting `paused` from any program clears it: the menu, the hot key, `recall pause`, `recall resume` and `POST /v1/control` all do, without code of their own, so a pause you chose can never be undone by an old timer. The app resumes only when the file still says paused with an end that has passed, and it reads the file each time, so a restart resumes on time too.

### 2026-11-29: A stopped screen stream is restarted, and says so

`DisplayStream` now hears ScreenCaptureKit's `didStopWithError` (the user clicked stop in the screen sharing menu, a display went away, the permission was taken back). A change of displays counts too. `FrameRecorder` saves what is open, shows "stopped (reason), trying again in N s" and starts again after 2 s, doubling to at most 60 s. A failed start retries the same way, where before it gave up until the next switch change. A save or encode failure shows as "last failure" until the next good save.

### 2026-11-29: Browser windows fail closed in the video, front or not

The filter used to include every browser window whose title was not private, and only the front window had its address checked. A bank page in a window beside the one you typed in went into the video. Now every refresh reads the address of each on-screen browser window through Accessibility, matching ScreenCaptureKit's windows to Accessibility's by position and size, at most 1.5 s per refresh. A browser window stays in the picture only when its address was read and its site is allowed. A private window, a blocked site, an unreadable page, a window we could not match, and a window that is not on screen (another Space, minimized) are all left out. Without Accessibility every browser window is left out.

Between refreshes, `CaptureGate` lists the windows on the display for every frame, which takes about a millisecond, and drops the frame when a browser window is new or its title changed since its address was checked, when another app shows a private window title, or while a new filter is being applied. A title change also asks for a refresh at once. The front window check (`FrontWindowCheck`) now runs when the frame is captured instead of when it is handled. Refreshes run one at a time (`CoalescingRefresh`), so an older window list can no longer finish last.

What is left: a page that turns into a blocked site without changing its window title stays in the video until the next refresh, at most about 2 seconds plus the address reads, unless it is the front window, which is checked on every frame. The cost: browser windows on other Spaces are left out until you switch to them and a refresh clears them, and frames are dropped for a moment whenever a browser title changes.

### 2026-11-29: System audio hears nothing while a browser window is in doubt

The system audio filter leaves out the apps on the exclusion list. A live run proved ScreenCaptureKit drops an excluded app's sound: a player on the list was silent in the saved clip within 2 seconds of the filter change, and silent from the start in three runs where it had been playing for 5 seconds. In one run where it had launched only 2 seconds before call mode, 7 seconds were heard before a refresh listed it. Two things cannot be left out one app at a time. ScreenCaptureKit only lists apps with a window, so an excluded app playing with its window closed is heard. And a browser plays its sound from helper processes it never lists: with Chrome left out of the filter, a page's audio was still saved, 20 of 26 seconds with sound.

So the filter fails closed. While a browser has any window the video leaves out (private, blocked, unreadable, or not on screen), or an excluded app runs without a window, the filter includes no app and system audio records silence. The status line says "system recording (silenced: ...)" so it is not silent about being silent. The other choice was to leave out only the browser, and the live run showed that does not work. The cost is real: with a browser window on another Space, call mode records nothing from the other side of a call. Core Audio process taps could leave out single processes, but they need a new permission prompt, which this work may not add.

### 2026-11-30: System audio waits for the privacy survey before it is kept

A verification run with call mode on and an Incognito window playing in Chrome saved one transcript row before the filter left the sound out. The filter was right at start, but a source that appears later is heard until the next survey notices it, about 2 seconds plus the survey itself, and that audio went straight to the chunker.

Now nothing from system audio reaches the chunker until a survey has cleared it. `SystemAudioInput` still surveys once before it starts the stream, so the first buffer already has a filter. Every buffer then waits in memory (`HeldSystemAudio`). A survey that starts at time T and finds nothing new releases every held buffer that ended by T. A survey that finds a new excluded app, or a reason to hear nothing, applies the new filter and drops every held buffer that started before the new filter was applied plus 2 seconds, because the live run saw ScreenCaptureKit take up to 2 seconds to silence an app. If the filter update fails, the held audio is dropped anyway. Surveys run one at a time, and one that was asked for while another ran runs right after it, so an older survey can never release audio a newer one would drop.

Surveys run every 2 seconds and take up to about 1.5 seconds (the browser address reads), so audio waits 2 to 4 seconds. The hold is capped at 10 seconds (640 KB); past that, the oldest audio is dropped, so a stalled survey loses sound instead of keeping it. Pause, delete, lock, call mode off and quit drop what is held. The microphone path does not wait.

What is left: an app that starts playing and quits again between two surveys, so that neither sees it, is kept. Turning call mode off, locking the screen and quitting lose the last 2 to 4 seconds of system audio, because no survey has cleared them yet. The SCStream code moved to `ScreenCaptureAudioSource`, so tests drive `SystemAudioInput` with a fake source and a fake survey.

### 2026-11-30: The repeated system audio rows were repeated sound, not a chunk saved twice

A verification run on 91ef991 read the system rows of one call as a 30-second chunk saved twice, the second copy one chunk later. The rows do not fit that. Parakeet gets a fresh decoder state per chunk, so the same samples give the same rows with the same offsets. Here the later rows split the words differently, only one of 14 rows matches another exactly, and the repeats come 35 to 38 seconds after the first copy, not one chunk length (about 28 seconds there). That fits a clip of about 36 seconds playing twice. No code path hands one chunk over twice: a stream restart, a device change, lock and call mode off save the open chunk once and empty the chunker; pause and delete empty it without saving; the catch-up transcribes a saved segment only when it has no transcript rows, and a live chunk whose segment already has rows is skipped. Two guard tests number every sample and check that none lands in two chunks: one replays the 84-second call from that run with a survey every 2 seconds, the other goes through a filter change, a device change, call mode off and on, lock, pause and delete with both streams.

### 2026-11-30: Every browser window is read, and only a window that fails silences system audio

A verification run saw call mode drop a browser's sound while one of its windows had never been in front. Recall turned on Chrome's and Electron's web accessibility tree (`AXManualAccessibility`) only for the front app, and read addresses only for windows on screen. Every refresh now turns it on for each browser it reads, and reads every window of every browser, on screen or not. A ScreenCaptureKit window is matched to an Accessibility window by place and size, and an off-screen window only to a minimized one. Accessibility lists minimized windows but not windows on other Spaces, so a window on another Space never gets a borrowed address from a window of the same size on this Space.

The video uses the same reads, so a minimized window whose address was read and allowed is no longer left out. A window on another Space is still left out until you switch to it.

For sound the rule is narrower than for pixels, because ScreenCaptureKit leaves sound out per app, not per window. System audio is silenced only when a browser window has a private title, shows a blocked site, or was matched to an Accessibility window whose address could not be read (no address, or two windows at the same place that disagree). A window not read before the 1.5-second budget ran out counts as unreadable, and without the Accessibility permission every browser window does. A window Accessibility does not list at all, on another Space or a small helper window, is judged by its title alone. The cost: a blocked site playing in a browser window on another Space is heard, unless its title marks it private. When one browser has an allowed window and a blocked one, system audio is still silenced as a whole, because leaving out only the browser does not catch its helper processes (see "System audio hears nothing while a browser window is in doubt").

A silent probe from a terminal (counts only, no window opened or focused) could not settle what Accessibility returns for minimized windows and windows on other Spaces: Chrome answered every window request from that process, including the focused window, with its application element, with no position and no address, with or without `AXManualAccessibility`. The rule above follows Apple's documented behavior, and the real-run check is left to the lead.

### 2026-11-30: A browser window that was not read silences system audio

This replaces the part of "Every browser window is read, and only a window that fails silences system audio" that judged a window Accessibility does not list by its title alone. That let a blocked site playing on another Space, or in any window of a browser whose Accessibility answer had no usable windows, reach the recording, and Recall fails closed on privacy. Now a normal browser window (layer 0, at least 100 by 100 points) silences system audio unless it was read as an allowed site; smaller windows and windows above layer 0, such as tooltips and helper windows, are still judged by their title, and the video already leaves every unread browser window out.

### 2026-11-30: Browser windows are matched by place, then by title

A review of PR 32 found two ways the sound rule fired in ordinary use. Two browser windows at the same place and size (a second window opened on top of the first) matched the same two Accessibility windows, disagreed, and both came back unreadable. And a window on another Space, which is neither on screen nor minimized, never matched any Accessibility window, so it always silenced system audio.

`BrowserWindowAddresses` now matches a ScreenCaptureKit window to Accessibility windows at the same place and size, and narrows them by title (`AXTitle` against the ScreenCaptureKit window title) unless the window is on screen, alone at its place, and has exactly one match. The on-screen and minimized test is gone, so a window on another Space is read whenever Accessibility lists it. When more ScreenCaptureKit windows share a place and a title than Accessibility lists, all of them are unreadable, because Recall cannot tell which one Accessibility gave it. A window Accessibility does not list at all is still not read, and it still silences system audio.

What we could establish about Accessibility and other Spaces: Apple's documentation for `kAXWindowsAttribute` says nothing about Spaces. Window managers that need every window (Hammerspoon, AltTab) document that the public API lists only windows on the current Space plus minimized ones, and reach other Spaces through private calls Recall will not use. A silent probe on this Mac (counts only) could not check it: the screen was locked, and while it is locked every app, not only Chrome, answered the windows request with copies of its own application element (`CFEqual` to it, no position, no size, no minimized flag), and the system-wide focused-application request failed with `kAXErrorCannotComplete`. `AXManualAccessibility` was unsupported at that moment and `AXEnhancedUserInterface` was already on, set by another assistive app. That fits the earlier terminal probe that got application elements back from Chrome, which may also have run with the screen locked. Whether an unlocked Chrome lists windows on other Spaces is still unknown, and the code works either way: listed windows are read, unlisted ones fail closed.

### 2026-11-30: The silenced status says why

"silenced: a browser window is private, blocked or not read" did not tell you what to fix. `AudioPrivacySurvey` now returns an `AudioDoubt`: Accessibility not granted, a private window, a blocked site, a window that could not be read, or a window list that could not be read. The first four name the browser by its app name (`SCRunningApplication.applicationName`), never a window title or an address. When several windows are in doubt, the status shows the one with the clearest fix: a private window first, then a blocked site, then missing Accessibility, then an unread window.

### 2026-11-30: Audio heard while the filter hears nothing is dropped

A survey that kept the "hear nothing" filter used to release the held audio like any other survey, trusting the empty filter to have delivered silence. Now `SystemAudioInput` holds nothing while its filter is `.hearingNothing`, and a survey that ends with that filter drops what is held instead of releasing it. If ScreenCaptureKit ever lets sound through an empty filter, it never reaches a transcript.

### 2026-11-30: A browser window that opens during the hold spoils it

A survey only sees the windows that exist when it runs. A private window opened and closed between two surveys, about 2 seconds apart, left the next survey clean, and the held audio from that window was released. Polling faster would only shrink the gap.

`BrowserWindowEvents` registers an `AXObserver` for `kAXWindowCreatedNotification` on every running browser, and on each browser that launches later. It needs only the Accessibility permission Recall already has, and runs on the main run loop. Each new browser window, and each browser launch, records the time in `SystemAudioInput` and asks for a survey at once. The next survey that started after that time releases only the held audio that ended before it and drops the rest up to the survey's start. So a window that opened and closed inside the hold costs the audio from its opening to the next survey, a few seconds, and never lets it through.

What is left: only new windows are watched, not title changes, because a title changes on every tab switch and page load and would drop sound around each one. A page in an existing window that goes to a blocked site and back between two surveys without opening a window is still kept. Without Accessibility nothing is watched, but then every browser window is unread and system audio is silenced anyway.

### 2026-11-30: Unread picture in picture and popups count

The sound rule judged an unread browser window by its title alone unless it was on layer 0 and at least 100 by 100 points. A picture-in-picture video floats on layer 3, and a sign-in popup can be smaller than 100 points, so a blocked site playing in either was heard. Now an unread browser window is in doubt when it has a title, or when it is on layer 0 to 3 and at least 100 by 100 points (`ScreenWindow.mayShowAPage`). Only untitled windows that are small or above the floating layer, such as tooltips and menus, are still cleared. The cost: playing picture in picture from any site silences system audio while the window cannot be read.

### 2026-11-30: A privacy survey has 5 seconds

A survey that threw returned without a word, and one that hung (a ScreenCaptureKit list or an Accessibility read that never answered) held the one-at-a-time survey line forever. Either way held audio aged out of the 10-second hold while the status said "recording". Now every survey, the first one at start included, runs against a 5-second deadline (`SurveyDeadline`). A survey that throws or runs out of time drops what is held and sets the status to "silenced: the privacy check failed" or "silenced: the privacy check did not finish" until a survey succeeds. A hung survey's task is cancelled and left behind, so the next survey can run. At start, a failed or late survey fails the start like any other error. Tests drive the deadline with a timer they fire themselves, so no test sleeps.

### 2026-11-30: A busy database keeps the saved file and tries again

A delete purges under the write lock: an FTS optimize and a TRUNCATE checkpoint, 1.2 s on 100,000 moments and more on a bigger history. An insert from the recorder in another process waits 5 seconds (the busy timeout) and then fails with SQLITE_BUSY. `SegmentSaver` and `AudioSegmentSaver` then deleted the encrypted file they had just written, so a long purge could lose a 5-minute video segment or an audio chunk.

Both savers now run the insert through `BusyRetry`, 6 tries in all, each with SQLite's own 5-second wait, so a purge can hold the lock for about 30 seconds before a save gives up. On SQLITE_BUSY or SQLITE_LOCKED the file is kept, even when the last try fails; any other error deletes it as before, because it will not succeed later. A file kept that way has no row, and `MediaSweep` removes it after 15 minutes. The tests set the saver's busy timeout to 0 and hold the write lock from a second connection, so they wait for nothing.

### 2026-11-30: A delete whose scrub did not finish says so and finishes later

`deleteRecords` set `purged` to false when the FTS optimize or the TRUNCATE checkpoint threw or could not empty the WAL, and `recall delete` printed "Deleted ..." anyway. The rows were gone and the external-content triggers had taken the words out of search, but old copies of the pages could still sit in the WAL or in index segments.

Now an unfinished purge leaves an empty marker file, `recall.db-purge-pending`, next to the database. The summary starts with "Removed" and says the text is gone from search and the scrub will finish later. `RecallDatabase.finishPendingPurge()` runs the full purge when the marker is there and removes the marker when it finishes; the app calls it from its 5-second housekeeping, off the main thread and never twice at once. Retention's purge and the next delete's purge include the text indexes while the marker is there. A file, not a table, so no schema change was needed, and a second program sees the marker too.

### 2026-11-30: The embedding worker leaves with its parent

The worker quit only when its standard input closed. A worker stuck inside the model never read again, so it outlived a quit or a crash of the app and kept its model and its CPU. `recall index worker` now watches its parent with a dispatch source on the parent's process ID (`ParentWatch`) and exits as soon as the parent does, from a thread of its own, even while another thread is inside the model. If the parent is already gone when the worker starts (its parent ID is 1, or the process no longer exists), it exits at once.

`EmbeddingEngine` got a `stop()`, which does nothing for in-process engines, and `EmbeddingIndexer.stop()` calls it, so sleep, lock and quit end the worker and free its 66 to 207 MB. The next round starts a fresh worker.

### 2026-11-30: Rows failing one after another are the model's fault

A row that failed 3 times got a failed marker, whatever the cause. When the worker could not run at all (a broken model file, a library that crashes on every input, no memory), every pending row failed and was marked, and only `recall index retry-failed` brought them back.

Now `EmbeddingIndexer` holds back the marker. A failed row joins a streak; the next row that embeds proves the model works, so the rows in the streak are marked then, and a streak at the end of a batch is marked too. When 3 rows fail one after another (`faultStreak`), the indexer marks none of them, stops the worker so the next try starts a fresh one, and throws `EmbeddingIndexerFault`. The running indexer then waits 30 seconds, doubling after each fault to at most 30 minutes, and resets the wait after a round that works. `recall index run` reports the fault and exits.

### 2026-11-30: A transcript of only blank lines is done

The pending query left out transcripts whose `trim(text)` was empty, but SQLite's `trim` takes off spaces only. A transcript of newlines stayed pending, the chunker gave it no chunks, and the indexer skipped it without a mark. 16 of them filled every batch, and the rows behind them never got a vector. The pending and count queries now trim every whitespace character the chunker trims (`EmbeddingStore.hasText`, ASCII and Unicode spaces and line breaks), so such a row counts as done and never waits. A row that still reaches the indexer with no chunks gets the failed marker, so it cannot hold up the queue either.

### 2026-11-30: The comment check covers bench and .gitignore, and CI runs its self-test

`scripts/check-no-comments.sh` read `Sources`, `Tests`, `scripts`, `.github` and `Package.swift`, so a comment in the Python benchmark or in `.gitignore` passed. Both are in its list now. It asks `git ls-files` for those paths, which lists nothing for a folder that does not exist, so a checkout without `bench/` still passes. CI also runs `--self-test` as its own step, so a change to the parser that stops catching a case fails the build instead of passing quietly.

### 2026-11-29: The meaning index tries the model again

A model download that failed at login (no Wi-Fi yet) used to stop indexing until the next launch. `EmbeddingIndexer` now tries again after 60 s, doubling to at most 30 minutes, and its status says "waiting for the model (...)".

### 2026-11-29: A deleted data folder stops the app

SQLite keeps writing to a deleted file, so after `rm -rf ~/Recall` the app went on "recording" into nothing. `DatabaseFileWatch` remembers the device and inode of `recall.db`, and the 5-second housekeeping compares them. When the file is gone or replaced, the app drops what the recorders hold, stops every source and shows the error with Retry.

## Milestone 2: Review fixes, meaning search

### 2026-11-30: The model runs in a child process

A verification run saw RecallApp die with SIGSEGV inside BNNS, under the BERT attention layer, while the meaning indexer embedded a saved screen-text row. Swift cannot catch a native crash, so the recorder died with it, and it died again about 4 seconds after every relaunch on the same data. `recall index run` exited 139 the same way.

I could not reproduce the fault from synthetic input (see "What the fault-finding runs ruled out" below). So the fix does not depend on knowing the cause. Embedding now runs out of process: `WorkerEmbeddingEngine` starts the bundled `recall` in a hidden `recall index worker --tier <tier>` mode, writes one JSON line per text to its standard input and reads one JSON line back. The worker loads the model and nothing else. It never opens the database or the Keychain, and it gets only `HOME`, `TMPDIR` and `RECALL_MODELS_DIR` from the parent's environment. A child that crashes, quits or gives no answer in 120 s is killed and the call fails; the next call starts a fresh child. It is a plain `Process` with pipes: no XPC service, no new entitlement, no new permission prompt.

The cost, measured on this Mac with the release `recall` from `scripts/build-app.sh`, at background priority on battery in low power mode, 1,200-character texts. The heavy tier (bge-small) was ready in 0.48 s, gave its first vector at 0.71 s, then took 320 ms per text and held 207 MB resident. The light tier (potion-base-8M) was ready in 0.18 s, gave its first vector at 0.19 s, then took 2.6 ms per text and held 66 MB. That memory is the model the app used to hold itself, now in a second process. The app no longer loads it, so the total stays about the same. The pipe and JSON add well under a millisecond per text, which is small next to either model. The app and `recall index run` pay the model load once per worker. `recall search` and the local server pay it once per process, which adds the load time to the first meaning search.

In process was the other choice. It is cheaper, but one bad row stops the recording for good, and a recorder that must not die from a model bug cannot accept that.

### 2026-11-30: A row that fails to embed is marked and skipped

The indexer embeds one row at a time, and the worker embeds one text at a time, so a bad row cannot poison the others in its round. A row that fails 3 times in a row (an error, a timeout or a crashed worker) gets a marker in the embeddings table it already has: model `failed:<model id>`, chunk 0, an empty vector. The pending query skips rows with a marker, so a failed row is not tried again on every launch. No schema change was needed, and the marker goes away on its own when the row's text changes (the existing triggers), when the row is deleted (the cascade) or when the model changes. `recall index status` and the app's status line count failed rows, and `recall index retry-failed` clears the markers so a later model fix can try them again. Keyword search still finds failed rows.

Hybrid search falls back to keyword search, with a note, when the model throws or the worker crashes. Meaning-only search still reports the error.

### 2026-11-30: The model sees one text at a time, cut to its own limit

The engine used to send all chunks of a row to `batchEncode` as one padded batch with a fixed 512-token limit. It now encodes each text on its own, cut to `max_position_embeddings` from the model's `config.json` (512 for bge-small-en-v1.5; potion-base-8M is a static model with no limit), and one call at a time per model, because an actor lets a second call in while the first waits for its tensor. A 1,200-character chunk is not a token limit: CJK text or long runs of symbols can tokenize to well over 512 tokens, and the library cut those silently. Both engines run on the CPU only (`MLComputePolicy(.cpuOnly)`).

### 2026-11-30: What the fault-finding runs ruled out

`RECALL_LIVE_EMBEDDINGS=1 RECALL_LIVE_FAULT_CASE=<case> swift test --filter LiveEngineFaultTests` runs one input shape through the library's own batch path with the old options, one case per process so a native crash cannot hide the next. None of these faulted: empty and whitespace-only text; 1, 10, 511, 512, 513, 2,000 and 50,000 characters; 510 to 513 and 2,000 tokens; emoji with joiners, stacked combining marks, 1,200 CJK characters, a 10,000-character line with no spaces; padded batches of 2 and 16 mixed lengths, 16 full-length texts; four concurrent calls on one loaded model; every sequence length from 1 to 520 tokens of short and of 5-letter words; and short ASCII lines with a long URL-like run, the shape of the rows near the crash. The lead reruns `recall index run` on the kept data from the verification run to see whether the worker now marks the row failed.

### 2026-11-30: `recall visual check-exclusion` hops to the main actor

The command was a plain `ParsableCommand` under an async root command, so its `run()` ran on a cooperative thread and `MainActor.assumeIsolated` trapped at once. It is now an `AsyncParsableCommand` whose logic is a `@MainActor` function, so the call hops to the main thread before it draws the window. No other CLI command uses `assumeIsolated`.

### 2026-11-30: Tests keep their temp files to themselves

`EncryptedFileStore` takes a `playbackFolder`. The app and CLI still use `$TMPDIR/recall-playback`, which `MediaSweep` cleans, but every test store puts its playback copies inside its own data folder, so one test's leftover copy can no longer fail another test. The fake embedding worker in the tests ends itself with SIGKILL instead of SIGSEGV. `WorkerProcess` still sees a process ended by a signal and reports it as crashed, and macOS writes no crash report for SIGKILL, so a test run no longer leaves about 27 reports in `~/Library/Logs/DiagnosticReports`.

## Milestone 2: Storage fixes

### 2026-11-29: Keys are made add-only, under a lock shared by every process

Two Recall programs opening a new data folder together (the app and `recall mcp` at login, say) could each make a key, and `KeychainKeyStore.writeKey` turned SecItemAdd's errSecDuplicateItem into SecItemUpdate. The second key replaced the first, and whatever the first process had written could never be read again. A six-process test lost five of six databases this way.

`KeyStore` now has `readKey` and `addKey` only, and there is no way to replace a saved key. `addKey` returns false when a key is already there. `loadOrCreateKey` always returns the key it reads back after adding, so the loser of a race uses the winner's key. Deciding to make a key (including the "the file has data but the key is gone" check) runs under an exclusive `flock` on `recall.db-keys.lock` in the data folder. The kernel drops an `flock` when the process dies, so a crash cannot leave it stuck.

The lock and the create-if-absent logic do not care where keys live, so the two-process tests (`Tests/RecallTestHelper`) race against a file-backed key store that overwrites, the way the old Keychain code did. That store is in the test helper only; no shipped program can select it.

### 2026-11-29: No test touches the real Keychain

This replaces "The Keychain test runs locally and is skipped in CI" above. That test read and wrote throwaway Keychain items from the unsigned `swift test` binary, and such a binary can raise a Keychain password dialog for the person running the tests. `KeychainKeyStore` moved to its own module, `RecallKeychain`, and calls SecItemCopyMatching, SecItemAdd and SecItemDelete through `KeychainCalls`. Its tests pass fakes that return codes such as errSecDuplicateItem. RecallStorage has no default key store any more, so storage code and its tests cannot reach the Keychain by leaving out an argument; RecallKit adds the Keychain shortcuts the app and CLI use. The real-Keychain race is left for a manual run from the signed app bundle's `recall`.

### 2026-11-29: Opening the database holds a schema lock

The schema version was read outside the write transaction, so a second process opening an old file at the same moment ran the same step again and failed with "table already exists". Opening now holds an `flock` on `recall.db-schema.lock` while it switches to WAL and migrates, and `Schema.migrate` re-reads `user_version` after BEGIN IMMEDIATE and skips a step another connection already ran. Either one alone fixes the race the test found; the lock also keeps two brand-new opens from tripping over each other's switch to WAL, which a test hit as "database is locked".

### 2026-11-29: What delete scrubs, and how

A delete used to leave the words readable to anyone with the key: FTS5's `delete` for an external-content table only adds a tombstone, so the old index segment kept the words, and the WAL kept old copies of the changed pages. Now:

- Every connection runs `PRAGMA secure_delete = ON`, which overwrites deleted content with zeros. FAST would be cheaper, but SQLite says it leaves "forensic traces on freelist pages" (https://www.sqlite.org/pragma.html#pragma_secure_delete). FAST happened to pass our small test, which is not a reason to trust it.
- After `deleteRecords` commits, both FTS tables run `optimize`, which merges every index segment into one (https://www.sqlite.org/fts5.html#the_optimize_command). The merge drops tombstoned entries, and secure_delete zeroes the old segment pages.
- Then `PRAGMA wal_checkpoint(TRUNCATE)` copies the pages back and cuts the WAL to zero bytes (https://www.sqlite.org/pragma.html#pragma_wal_checkpoint). It reports busy when another connection is reading; the delete still counts, `DeletedRecords.purged` is false, and the copies go at a later checkpoint.
- Retention deletes no text, so it only checkpoints. Meaning-search vectors go with their rows (`ON DELETE CASCADE`) and secure_delete zeroes them.

Each step was proven needed by removing it: without `optimize` one page of `recall.db` still held the word, with secure_delete OFF two did, and without the checkpoint three WAL frames did. The test decrypts every page of both files with the raw key (SQLCipher's page layout: AES-256-CBC, a per-page IV at the end of each page, https://www.zetetic.net/sqlcipher/design/) and looks for the bytes.

Cost, measured on a synthetic database of 100,000 moments of 150 words plus 20,000 transcript segments (221 MB), on battery: deleting 5 minutes took 0.21 s and `optimize` 1.2 s. FTS5's `secure-delete` option (https://www.sqlite.org/fts5.html#the_secure_delete_configuration_option) also passed the test with no `optimize`, and its purge was free, but it doubled the delete (0.43 s) and would add that cost to every moment update, which happens every few seconds while a window's text grows. It also changes the index format so FTS5 before 3.42 cannot read it. Deletes are rare and updates are constant, so `optimize` on delete wins. A full `VACUUM` took 1.5 s and is not needed: secure_delete already zeroes freed pages, and VACUUM only shrinks the file.

What this does not do: it cannot reach older copies of pages that the SSD keeps until it reuses the blocks, APFS snapshots, or Time Machine backups of the data folder. Those are encrypted pages, so reading them needs the key. README "Known limits" says this to users.

### 2026-11-29: One sweep for leftover files

Three findings had the same shape: a file nothing points at and nothing removes (a failed unlink after a delete, a crash mid-write leaving `.<name>.enc.partial`, a crash during playback leaving a plain copy in `$TMPDIR/recall-playback`). `MediaSweep` removes media files with no audio or video row, hidden files under `media`, and playback copies, but only files unchanged for 15 minutes, because a younger file may still be written or its row not saved yet. The app runs it at launch on a background queue, and the retention job runs it every time. We chose a sweep over a `pending_file_deletes` table because it also catches crash leftovers and needs no migration. Hidden files no longer count as saved media, so a leftover `.partial` cannot block making a new media key.

### 2026-11-29: Timeline and transcript pages are cut in SQL

`/v1/timeline` and `/v1/transcript` (and `get_timeline`, `get_transcript`) read every row in the range, then kept `limit`. The stores now take a `limit`, and the transcript store a speaker filter, in SQL. The server reads `limit + 1` rows from each table, merges them and cuts the page; one more than the limit from each is enough to fill the page and know whether more follow. `limit=1` since 2000 over 60,000 moments of 2 KB went from 0.97 s and 301 MB to 0.01 s and 2 MB. The speaker filter compares ASCII case only (`COLLATE NOCASE`); the old Swift filter also folded other scripts.

### 2026-11-29: Server token writes and slow handlers

Every token write uses its own temp file name, and first creation links the file into place, which keeps a token another process saved first. Rotation still renames over the old one. The 10 s connection deadline now covers reading the request only; the handler gets 120 s and answers 503 after that, so a first search that waits on the embedding model is no longer cut off with 408 while it keeps running.

## Reasons that used to be code comments

### 2026-11-30: Why these pieces are shaped the way they are

The comment strip moved these reasons out of the code. ARCHITECTURE.md, "Details that used to be code comments", has the matching facts about how things work.

- **Separate database and media keys.** A bug in the media file code can never weaken the database, and the other way round.
- **1 MiB media chunks.** At that size the 28 bytes of nonce and tag per chunk do not matter, and memory use stays flat.
- **Retention deletes video first.** Video is by far the largest data Recall keeps. The text moments its frames pointed at stay, because they are small and are what search reads.
- **Frame rows alone are not a delete.** Deleting `frames` rows leaves the pixels in the video file, which is why "delete the last N minutes" deletes whole segments.
- **A deleted database stops the recorders without saving.** A normal stop saves buffers, which would write into the deleted file and make the deleted data folder again, so the app drops what the recorders hold first.
- **A delete clears the merge state.** `CapturePipeline` keeps the last moment and its unredacted snapshot to merge growing text. After a delete it forgets both, so a deleted moment is never updated again and its unredacted text leaves memory.
- **Password managers are excluded as whole apps.** Their windows are full of secrets, and the redactor cannot be trusted to catch all of them.
- **A bad redaction regex stops the program.** It is a bug in our code, and skipping the rule would let secrets through.
- **The entropy threshold is 3.5 bits per character.** English words score about 2 to 3 and random base64 above 4.
- **A broken `config.json` stops Recall.** Falling back to the defaults would drop exclusions the user relies on.
- **The data folder is `~/Recall`.** A plain folder in the home directory is easy to find, back up or delete.
- **`ScreenSnapshot` and `Moment` are separate types.** Exclusion and redaction must happen before a snapshot becomes a saved moment, and two types make that order hard to skip.
- **Change detection on a 160 by 90 thumbnail.** Comparing two full 5K frames would cost more than encoding them.
- **The recorder keeps only the newest 2 frames in its queue.** When saving falls behind, old frames are dropped instead of holding ScreenCaptureKit's buffers.
- **Save before sleep.** Devices stop during sleep, and a chunk that spanned a night would also carry wrong times.
- **The sound threshold is RMS 0.01, about -40 dBFS.** Quiet speech is louder, and a quiet room on a laptop microphone usually sits around -50 to -60 dB.
- **Speech stretches are capped at 10 minutes.** bench/ measured the offline diarizer on 10-minute recordings.
- **RRF uses k = 60.** The value comes from Cormack, Clarke and Büttcher (2009). A larger k flattens the difference between ranks.
- **Dependencies.** SQLCipher comes as a prebuilt framework, so nobody installs it with Homebrew. FluidAudio is pinned to the version bench/ measured with only the Diarizer trait, which leaves out text to speech and a prebuilt text normalizer, and only `RecallAudio/Engines` imports it. Embedding models download on first use, never at build time. `RecallKeychain` is its own module so storage code and its tests cannot reach the Keychain by accident.
- **CI runs on every pull request, whatever its base.** Stacked pull requests get checked too. A new push to the same branch cancels the run still going.

## Milestone 2: Second review of PR 32

**A failing streak gets a second chance on a fresh worker.** Three rows in a row that fail to embed used to stop indexing as a model fault, so three bad rows at the head of the queue stalled the index for good. Now the indexer restarts the worker, embeds a fixed probe text it knows is good, and retries each row of the streak once. A row that still fails is marked failed, and only a failing probe counts as a model fault, which marks nothing and backs off as before.

**Browser launches fire before any window watch is set up.** A launch used to reach the audio filter only if Recall could also attach an Accessibility observer, so a failed observer or a missing permission lost the event. The launch watch now runs from the start, observers that fail are retried after 0.25, 0.5, 1, 2 and 4 seconds and then every 30 seconds, a quit browser is forgotten, and a permission granted mid-session is picked up within 5 seconds.

**A place with fewer Accessibility windows than snapshot windows is unreadable unless titles pair one to one.** When two browser windows share a frame and Accessibility lists only one, the listed window can carry the title of the unlisted one, which gave a blocked window an allowed address. Titles pair one to one only when every listed title is unique among both lists and every on-screen window at the place has a listed title, because Accessibility lists every window on the current Space. Any other mix makes every window at that place unreadable, which silences system audio rather than guessing.

**`EmbeddingIndexer.stop()` returns only after the loop has ended.** Stop used to cancel the loop and return, so the loop could still be inside a request or start a worker afterwards. Stop now cancels the loop, stops the worker so a request in flight fails at once instead of waiting out its 120-second timeout, waits for the loop, and stops the worker again.

# Resource measurement

## 2026-11-29: How scripts/measure-resources.sh measures Recall

Issues #11 and #18 ask for real CPU, memory, battery and disk numbers for the README. These are the choices behind the script. `bench/resources/README.md` explains how to run it.

- **Python behind a bash wrapper.** The exact numbers come from two macOS functions, `proc_pid_rusage` and `proc_pidinfo`, and from `host_statistics` for the whole Mac. Python's built-in ctypes can call them, as `bench/measure.py` already does. Bash would have to parse `top`, and one `top` call cost about 0.8 s of CPU here, more than the app it measures. The script uses only the standard library on Xcode's `/usr/bin/python3`, so nothing needs installing. `scripts/measure-resources.sh` stays the command people type.
- **CPU from differences of the kernel's running totals.** `ps` reports a decaying average and `top`'s first sample counts from process start. Reading total CPU time at each sample and dividing the change by the seconds between gives the real use in that interval.
- **The whole process tree counts.** Helpers such as a model runner belong to Recall's cost. The tree comes from `proc_listchildpids`, because `ps -A` cost about 15 ms of CPU per sample.
- **Footprint, not RSS, for the README.** Physical footprint is Activity Monitor's number and counts GPU memory. RSS includes shared libraries and was about 4 times larger in the trial (65 MB against 17 MB).
- **No `top` POWER column.** It is a unitless score and too expensive to sample. The kernel's own per-process energy estimate (`ri_energy_nj`) is recorded instead and labelled as an estimate.
- **Battery numbers are whole-Mac, and a baseline gives Recall's share.** The battery cannot attribute power to apps. `--baseline` runs the same sampling with Recall quit, and `--compare` subtracts. On AC power the summary refuses to print a drain.
- **Default interval 10 s.** Every sample runs `pmset` twice, `ioreg` twice, `du` and `pgrep`. At 10 s that costs well under 1% of one core, measured and printed in every summary, against a 10% target for the app.
- **Nearest-rank p95, time-weighted average.** The average equals total CPU seconds over total time even if a sample runs late. Nearest-rank is the simplest percentile to check by hand.
- **CI runs the math test only.** It reads a made-up run with hand-worked answers and takes under a second. The live sampler test starts busy processes for about 30 seconds, so it runs only with `--self-test`.

## 2026-11-30: `--since YYYY-MM-DD` is always a Gregorian date

On a Mac set to the Buddhist or Japanese calendar, `Calendar.current` reads `2026` as a year in that calendar, so `--since 2026-11-28` landed centuries off. The `YYYY-MM-DD` form is ISO 8601, which is Gregorian by definition, so `SinceParser` now reads it with a fixed Gregorian calendar and keeps only the system time zone. `today` and `yesterday` still use the system calendar, since every calendar agrees on where midnight falls.

# Notes moved out of code from the main merge

The main branch brought in kanjali17's rules, exclusions and scripts with comments in them. This branch allows no code comments, so the reasons that are not obvious from the code live here.

## 2026-12-05: Why her redaction rules are shaped as they are

- **SendGrid keys** end in a lookahead for key characters, so a longer run is not a match and a key is never half masked. A key split over two lines is not masked.
- **Quoted passwords** may hold up to 256 characters inside closed quotes. With no closing quote the value runs to the end of the line, so a quote left open never leaves the password showing. A longer value is masked for its first 256 characters only.
- **Password names.** A bare `pass` is too common a word and `first_pass` is ordinary code, so `pass` counts only at the end of an uppercase name like `DB_PASS`.
- **Password assignments** need `:` or `=`, so the word in a sentence is left alone. Up to 40 spaces may sit on each side, for config files that line up their values. An unquoted value runs to the end of the line, up to 64 characters, and stops early at a comma or semicolon followed by a space, so `password: x, port: 22` keeps the port. A value that starts with `[` is already a mask from an earlier rule.
- **Password flags.** `--password=x` is already caught by the assignment rule. A value that starts with `-` is the next flag and one that starts with `<` is a placeholder in a usage line. Flags that start with `no-` or `ask-` take no value.
- **XML password elements** mask only the text between the tags, so the reader can still see which element it was.
- **Card numbers.** The regex finds digit groups of 3 to 19 digits joined by up to 8 separators (spaces, tabs, non-breaking spaces, line breaks, dots or dashes). That covers wide padding in PDFs and screen text, and a checkout form whose four boxes the text walker joins with line breaks. Lookarounds for digits stand in for `\b`, so a number glued to a word still counts. `CardNumberFinder` tries each group as a start and takes the longest stretch of whole groups that is a valid card, so a trailing security code is left alone. A card whose groups sit more than 3 characters apart must use every group in the run: a padded card stands alone between labels, but a padded table row always has cells left over, so a table of numbers is never masked.
- **Card prefixes.** Networks only issue numbers that start with 3, 4, 5, 6, 81 or 82 (RuPay), 2200 to 2204 (Mir) or 2221 to 2720 (newer Mastercard). Checking the prefix skips about half of the random numbers that pass Luhn, such as a row of years.

## 2026-12-05: Why the default exclusions are shaped as they are

- **Password manager apps** are skipped as whole apps instead of trusting the redactor. Strongbox and KeePassium are universal purchases, so the Mac app uses the iPhone app's ID (`com.markmcguill.strongbox`, `com.keepassium.ios`). `com.SiberSystems.RoboForm` is an earlier RoboForm ID its helpers still use. Authy Desktop was discontinued in March 2024 but may still be installed.
- **Password manager web vaults.** 1Password team vaults can be on any subdomain, and LastPass and Keeper serve the vault from their main site, so those whole sites are blocked, help pages included. Bitwarden, Google Passwords, Dashlane and Proton Pass have their own vault host, so the rest of their site is still captured. The bank and health part of the list is a starter list, not a complete one. People add their own sites with `excludedHosts`.
- **Private window markers** come from each browser's own string files. Chrome and Brave add " (Incognito)" or " (Private)" to the title and Firefox on the Mac adds "Private Browsing" after a dash. Japanese and Simplified Chinese Chrome use full-width parentheses with no space, so those entries must stay as they are. A translation another entry already contains, like Italian "In incognito", is left out. Edge and Safari translations are not public, so only their English titles are covered. Matching ignores case but not accents. An ordinary window whose title contains a marker, like "Notes (Private)", is skipped too, which is the safe direction. Nobody has opened a Safari or Brave private window to check its title, so a private window whose title lacks these words is judged like any other window.
- **Typed blocked sites.** Only a `://` before any path counts as the scheme, so the `https://` in `bank.com/go?to=https://other.com` is left alone. An entry that is empty after cleanup blocks nothing.

## 2026-12-05: Why her browser and parsing fixes are shaped as they are

- **Browser web apps.** Safari's "Add to Dock" apps and Chrome's installed sites each get their own bundle ID, so they are matched by prefix (`com.apple.Safari.WebApp.`, `com.google.Chrome.app.`). Without that, a page whose address Recall cannot read, such as a bank, was saved as if it came from a plain app.
- **Address bar text.** Browsers hide the scheme in the address bar, so bare text gets `https://`. A colon in the host may only start a port, so browser pages such as `chrome://password-manager` or Firefox's `about:logins` are dropped, because settings pages can show saved passwords.
- **Typed search words** are checked per Unicode scalar, not per Character. A Character can hold a letter and a `"` or `*` together, and keeping that quote breaks the FTS5 query. Combining marks stay in their word because the index folds them away: `résumé` with combining accents is stored as `resume`, so splitting at the accents would search `re sume`.
- **`--since` dates** are built from their parts and checked, because a date formatter rolls `2026-02-31` over into March.
- **Capture interval.** `nan` and `inf` parse as numbers, and every comparison with NaN is false, so `nan < 0.5` let it through and the capture loop spun without waiting.
- **Digest Markdown** is a pure function of `DigestSections`, so the layout stays the same every night whatever the model writes, and a test can check the exact text.
- **measure-resources** calls `/usr/bin/python3`, the copy that comes with Xcode's command line tools, so a Homebrew or virtualenv Python cannot change the result. A sampled helper process is reaped as soon as it exits, or it stays a zombie the kernel still reports and the sampler never sees it quit. The battery gauge refreshes about once a minute, so several 10 s samples in a row often repeat; an hour still gives about 60 independent readings.

# Fixes from the source read of 3fd80c3

## 2026-12-05: Each data folder has its own playback folder

The leftover sweep emptied `$TMPDIR/recall-playback`, which every copy of Recall on the Mac shared. A `retention run` on a throwaway folder, or a test copy of the app, could delete the real app's playback copies. Playback copies now go to `$TMPDIR/recall-playback/<id>`, where the id is the first 8 bytes of a SHA-256 of the data folder path, the same id the audio work folder uses. A sweep only empties its own folder. Copies left at the top of the old shared folder by an older build are no longer swept by anyone; macOS clears the temporary folder on its own.

## 2026-12-05: Media whose row stayed busy is added later

When the database stayed busy through every retry, the saver kept the video segment or audio chunk but never inserted its row, so the next sweep deleted the file as an orphan. Now the saver writes the row it could not insert beside the file, as `.<id>.row`, encrypted with the media key like the file itself. The sweep at app start and at the end of a retention run reads it, checks that the file has the recorded size and decrypts from start to end, inserts the row (with its frames, linked to screen moments the same way a live save does), and removes the `.row` file. A sweep that cannot read the media key keeps both files. A file that is missing, damaged, or whose row cannot be read counts as lost: it is written to `media-lost.log` in the data folder, and the sweep then removes the file. If the `.row` file itself cannot be written, the loss is logged at once.

`recall status` says plainly when media waits for its row and when media was lost, with a count and the time of the last loss. `recall delete --last` also removes waiting media written since the start of the deleted stretch, judged by the file's modification time, which is when the segment closed. That can remove a waiting segment that ended just before the stretch, which is the safe direction. A row is never written in plain text, so the folder shows only that a file waits, not when it was recorded beyond the day folder it already sits in.

## 2026-12-05: `recall status` shows an unfinished scrub

A delete whose scrub did not finish left only the `recall.db-purge-pending` file as a trace. `recall status` now prints a "Scrub pending" line while that file exists, and says Recall finishes it at its next start, delete or retention run.

## 2026-12-05: Audio after a dropped stretch starts a new chunk

The privacy hold can drop a stretch of system audio in the middle of a stream. The chunker kept appending what came after to the open chunk, so those rows got timestamps early by the length of the gap. `AudioChunker.append` now compares a piece's start with where the audio it holds ends. When the piece starts more than 1 second later, the chunker closes what it holds as a chunk (the same rule as at the end of a stream) and starts the next chunk at the piece's own time. Smaller differences are buffer timing and stay in one chunk.

## 2026-12-05: A browser's own pages count as read for system audio

Since `BrowserURLReader` stopped turning `chrome://` and `about:` text into an address, a new tab, a settings page or docked DevTools read as an unread window, and call mode silenced every app's sound while one was open. That is a common state, and those pages play no sound of their own.

`BrowserURLReader.page(in:)` now returns a `BrowserPage`: an address, an internal page, a source view of an address, or unread. `url(in:)` is `page(in:).address`, so the text path, the front window check and the video get exactly what they got before, and the tests on what the address bar may store did not change. Only the audio survey reads the new cases, through `BrowserWindowReads.internalPages` and `sourceViews`.

A window is an internal page only when all of this holds:

- Recall found the address bar by its label and read its value. A missing bar, or a bar whose value could not be read, stays unread.
- The walk went through the whole window inside its node and time limits. A walk that stopped early may have missed the real page.
- Every web area it passed has an internal or `view-source:` address. A web area with no address, a `chrome-extension:` page or a `file:` page keeps the window unread. That catches an extension that replaces the new tab page, where Chrome shows an empty address bar over extension content.
- The bar is empty, holds exactly the field's own placeholder (`AXPlaceholderValue`), or starts with one of the schemes chrome, about, edge, brave, vivaldi, opera, arc, devtools, chrome-search or chrome-untrusted. Chrome, Edge, Brave, Safari and Firefox all show a new tab as an empty field with a gray placeholder. Reading the placeholder from the field avoids a list of translated strings. Nobody has checked on a real browser whether an empty field returns an empty value or the placeholder text, which is why both count.

A web area with an `http` or `https` address still wins, so an address bar cleared while you type over a blocked page is judged by the page. `view-source:` is judged by what follows it: an internal target is internal, a web target is checked against the blocked sites like any address, and anything else is unread. `chrome-extension:`, `file:`, `javascript:` and `data:` stay unread.

A private title still wins, because the exclusion check on the title runs before any of this. The status reason for a window that really could not be read is unchanged.

The video does not change. It still leaves out every browser window without a stored address, internal pages and source views included. A settings page can show saved passwords, and the text path skips these pages for the same reason, so widening the video for them would undo that. Sound is different because ScreenCaptureKit cannot drop one window's sound, and an internal page makes none.

What is left: a DevTools window undocked into its own window has no address bar, so it still silences system audio. Nobody has checked which label Arc gives its address field. If it is not one of the three Recall knows, Arc's internal pages stay unread as before.

## 2026-12-05: `recall visual check-exclusion` measures its own window

A verification run printed "4.59% with every app, 4.59% through the filter" twice and failed. Three runs on the same Mac afterwards passed. The first gave 4.65% and 0.00% from the debug build. The second ran the same build from inside a bundle carrying the app's bundle ID, while the real Recall app ran under that ID too, and still gave 4.65% and 0.00%. So ScreenCaptureKit leaves out the process by process ID, and two programs sharing a bundle ID do not open a hole. On this display the square is exactly 4.65% of the screen, so the 4.59% in both shots may not have been the square at all. I could not reproduce that run, and its cause is still unknown. The old check counted magenta anywhere on the screen and never checked that its window was in the picture, so its output could not say whether the magenta was the square.

The check now:

- builds the filter through `CaptureSurvey`, the same type `ScreenCaptureFrameSource` uses to list the content, read the browser addresses and make the plan. Before, it called `capturePlan` with no browser addresses.
- finds its own window in ScreenCaptureKit's window list by process ID and title, and reports inconclusive when the window is missing or not on screen.
- counts magenta only inside that window's frame, and prints magenta elsewhere on the screen as a separate number that does not decide the result.
- takes a third shot through a plan that keeps its own process but leaves the window out because its title says "Incognito". That is the route private and blocked windows take (`exceptingWindows`), which the old check never exercised.
- calls it inconclusive when the window is less than 90% magenta without the filter, so a covered square cannot pass or fail.

No change to the plan or the filter was needed.

## 2026-12-05: Say what kind of browser window keeps system audio silenced

In call mode the owner's status read "silenced: a Google Chrome window that could not be read" all day, and nothing said which window. The audio survey now keeps, per browser, a short list of facts about each window it could not read, and `recall status` prints it under the audio line:

```
  Audio: mic recording, system recording (silenced: a Google Chrome window that could not be read), 3 clips saved
    Google Chrome: 1 window in doubt (not on screen, minimized unknown, layer 0, normal size, Accessibility did not list it)
```

The facts are fixed words: on screen or not, minimized or not (unknown when Accessibility did not list the window), the window layer, small or normal size, whether Accessibility listed it, whether a single match was walked, whether the address field was found and its value read, whether the walk hit its node or time limit, whether the survey's 1.5 second budget ran out before the window, and whether another window of the app has the same frame. No title or address goes in. The lines travel as `AudioSilence.details` into `SystemAudioInput`, out through a new `CaptureSource.statusDetails()`, and `LiveSources` indents them under the source's line, so they reach `app-status.json`, `recall status` and the menu. Each survey whose result differs from the last one writes one line with the same text to the unified log (category `audio`).

How an ordinary Chrome window ends up unread, from the code:

- On another Space, or full screen on its own Space while another Space is showing. ScreenCaptureKit lists it as not on screen, and Accessibility usually lists only the windows of the current Space, so there is nothing to read. It stays in doubt. That is needed: the window could be private with no marker in its title, or on a blocked site.
- Minimized. Accessibility does list minimized windows, so the window is matched by place and title and walked. It is in doubt only when that walk fails.
- Full screen on the current Space, or with the toolbar hidden by a kiosk flag. The page's own web area gives the address when Chrome reports it, which is the normal case. Without it the window stays in doubt, and has to.
- An installed web app or a site opened as a window. There is no address bar, so it depends on the web area's address, like the case above.
- The profile picker, and DevTools undocked into its own window. Both have no address bar and only internal pages. They were in doubt, which was wrong. A window with no address bar now counts as an internal page when the walk finished and every web area in it has an internal address. A web area with no address or a `view-source:` address keeps it unread.
- A popup opened by a page. Chrome gives it a read-only location bar, so it is usually read. When it is not, it stays in doubt, since it could show a blocked site.
- Picture in picture. It has no page and no bar, so it stays in doubt. That is needed: the video keeps playing from a tab that may sit in the background on a blocked site.
- A window still loading. The bar holds the address being loaded, so this is short-lived.
- A heavy page. The walk was one breadth-first queue, so on a page whose web area had no address, the page's own nodes could use up the 2,000 node or 200 ms limit before the toolbar's text field came up. The walk now goes through the browser's own interface first and the page content after it. It visits the same nodes, under the same limits, in a different order. Since main's fail-closed rule was merged in, a walk that the limits cut short never uses the address bar, so a heavy page with no address of its own goes unread. Unvisited page content could hold a frame on a blocked site, and skipping the page is the safer mistake than saving it under the typed address.
- The survey's overall budget of 1.5 seconds. With many windows open, the windows after the budget runs out stay in doubt. That is not changed here. The new facts say "the survey ran out of time before it" when this happens.
- A non-English address field label. Recall matched three English labels only. When none matches, the walk now takes the single text field inside a toolbar of the browser's interface, if there is exactly one, and only when its value reads as an address whose host has a dot. Two fields, a field outside a toolbar, or text such as a search word keep the window unread.

A text field inside page content no longer counts as the address bar, even when its label matches. The page's own web area address still wins over anything in a bar.


## 2026-12-05: The video leaves out apps by bundle ID, and the check measures that route

What was observed, all on the same code. `recall visual check-exclusion` passed twice (0.00% through "filter leaving out this process") when run from the signed bundle while another Recall build with the same bundle ID, from a different bundle path, was running. It failed twice for a second tester ("every app 100.00%", "leaving out this process 100.00%", "leaving out a private title 0.00%") when run from a copied signed bundle while a RecallApp from that same copied bundle was running and recording, started from a script with `RECALL_DATA_DIR` and `RECALL_KEYCHAIN_SERVICE` set. Older builds failed the same way under the same conditions. Leaving a window out by window ID worked in every run.

What is proven by those runs: an include filter that drops only the check's own process ID does not always drop the check's window. Excepting a window whose app is in the include list does drop it. The earlier section "`recall visual check-exclusion` measures its own window" concluded that ScreenCaptureKit matches by process ID. That holds for two bundles at different paths and not, it seems, for two processes from the same bundle path.

What is still a guess: that ScreenCaptureKit matches the include list by application identity (bundle path, or the LaunchServices application the process belongs to) rather than by process ID, so the CLI's window counts as the running RecallApp's. Nothing here proves which key it uses.

What Apple's headers say (`SCStream.h`, macOS SDK in Xcode on this Mac). `initWithDisplay:includingApplications:exceptingWindows:` "captures all windows owned by the passed in SCRunningApplications. Any windows that are an exception to the filter will not be shown if their owning application is in the provided list and will be shown otherwise." `SCRunningApplication` (`SCShareableContent.h`) has only `bundleIdentifier`, `applicationName` and `processID`, and `SCWindow.owningApplication` is nullable. Nothing documents how two running applications with one bundle are told apart.

That header sentence decided the hardening. The first plan was to also list every window of a left-out app in `exceptingWindows`. Under the header's own words, an excepted window whose owner is not in the include list is shown. Where ScreenCaptureKit matches by process ID, listing a password manager's windows there would put them into the video. So Recall does not list them. The check measures this with a diagnostic line, so a real run can say whether the header means it.

Case by case, for the include-list filter:

- An excluded app with several processes or instances. Every process whose bundle ID equals an excluded one is left out of the include list, whatever its path. A window of any of them is captured only if ScreenCaptureKit attributes it to an included app, and no included app shares the bundle ID. Left out under either matching rule.
- A helper process with a different bundle ID. Before this change it was included. A helper whose bundle ID starts with the excluded ID and a dot, or whose parent process is a left-out process (followed down the tree), is now left out. A helper started by launchd with an unrelated bundle ID (an XPC service) is still included. In practice those draw through the main app's windows rather than owning windows; nobody has checked a real password manager.
- A window whose `owningApplication` is nil. The include filter captures windows owned by listed applications, so it should not capture it. The plan records it with owner 0 in `appLeftOutWindowIDs` and does not except it.
- An app that is running but missing from `applications`. It is not in the include list, so its windows are not captured. Fail closed.
- Two apps sharing a bundle ID from different paths where only one should be left out. Exclusions are by bundle ID, so both are left out. Recall has no way to name one path.
- Recall's own windows. Before, only the current process ID was left out. Now every process with Recall's own bundle ID (`Bundle.main.bundleIdentifier`, which is the app's ID for the CLI inside `Recall.app/Contents/MacOS`) and every child of the current process is left out. An unbundled debug build has no bundle ID and leaves out its own process only.

What can still reach the video: a left-out app's window would leak only if ScreenCaptureKit attributes it to an included app whose bundle ID differs from it. The check prints the bundle ID ScreenCaptureKit reports for its own window's owner, so a run shows whether that ever happens.

The gap between surveys. The filter refreshes every 2 seconds and on every app launch or quit. A new window of a left-out app is not captured even before the refresh, because the include list names apps, not windows. A new app is not in the list until the refresh, so it is missing from the video for up to 2 seconds. A new private window of an included browser can appear for up to 2 seconds, as README says.

The check now takes five shots of its magenta window and prints no titles:

- every app, which must be at least 90% magenta or the run is inconclusive.
- the app left out by bundle ID: the bundle ID ScreenCaptureKit reports for the window's owner is added to the exclusion list, with no process left out by ID. This is the route an excluded app takes, and it decides the result.
- the window left out by ID, through its private title, with every process included. This decides the result too.
- diagnostic: only the check's own process ID left out. This is the old line and does not decide anything.
- diagnostic: the app left out by bundle ID and its window also excepted. This tests the header sentence above and does not decide anything.

It also prints its own process ID, the owner process ID and bundle ID ScreenCaptureKit reports, how many other processes share that bundle ID and their process IDs, and for each shot the number of included apps, the number of excepted windows, and whether a process with the same bundle ID is in the include list. A leak on a deciding line prints a line starting with `LEAK:` and exits with code 2. No permission, a window not on screen, a half-covered window, or an owner with no bundle ID print `Inconclusive` and exit with 1. A pass exits with 0.

## 2026-12-05: A browser in doubt silences system audio only while it plays

On the owner's Mac, Chrome keeps windows on other Spaces. Accessibility lists only the windows of the current Space, so nine Chrome windows were always in doubt: four real windows of about 2056 by 1168, four strips of 2056 by 158 that share a frame origin with them, and one of 320 by 200. Call mode never recorded system audio.

### The rule

- At start, if the process object list exists (`AudioObjectHasProperty` on `kAudioHardwarePropertyProcessObjectList`), `CoreAudioOutputWatch` registers a listener on that list and one on `kAudioProcessPropertyIsRunningOutput` of every process object. It reads each object's process ID, bundle ID (`kAudioProcessPropertyBundleID`) and parent process ID (`proc_pidinfo`). Read-only property access: no tap, no aggregate device, no audio unit, no capture.
- `OutputHistory` keeps, per process object, the stretches when its output flag was on. An object belongs to an app when its process ID is the app's, its parent is the app, or its bundle ID is the app's or starts with it and a dot. Chrome's helper has the Chrome app as parent.
- A browser in doubt (a private window, a blocked site or an unread window) no longer silences everything by itself, when it can be mapped. Its held audio is dropped only where it overlaps one of that browser's output stretches, widened to 250 ms before the flag went on and, after it went off, to the end of the first survey that started after it went off. While a stretch is open the filter hears nothing. Once a survey has seen the flag off, the filter goes back to leaving out the excluded apps only.
- When the flag turns on, the listener sets the filter to hear nothing at once, drops the held audio that overlaps, and then tells ScreenCaptureKit. The input drops incoming samples as soon as its own filter says nothing, so the source catching up later does not matter.
- If a survey decided to loosen the filter and the flag turned on in between, the loosening is skipped.
- A browser that cannot be mapped keeps today's rule: in doubt means everything is silenced. That is Safari (WebKit plays through a shared process parented to launchd), Firefox, and every browser outside the Chromium list in `PlaybackMapping` (Chrome, Chromium, Edge, Brave, Arc, Vivaldi, Opera). Only Chrome was measured. The others share Chromium's process model, which is reasoning, not a measurement.
- Behaviour stays as today for an app whenever the process list properties are missing, the list cannot be read, or the flag listener could not be registered for one of its objects.
- "Accessibility is not granted" and "the window list could not be read" still silence everything.
- An excluded app running with no listed window (a menu bar password manager) follows the same rule, mapped by its bundle ID.
- A process object seen with its flag on by a survey's own read, with no listener event first, counts as on since forever, so every held stretch is dropped. The same for every object already playing when the watch starts.

### The measurements it rests on

The lead's probe (side notes, "audio-flag-measurement.md") polled the same properties about every 0.1 ms. The flag turned on 91 to 97 ms after `afplay` was spawned and 2.2 to 4.8 ms after a Chrome `<audio>` element's `play()`. It stayed on 10 s after `pause()`, about 10 s after Chrome launched with nothing playing, and as long as a silent Web Audio context was open. Chrome's flag belongs to a helper whose parent is the Chrome app. No prompt appeared.

### What is reasoning rather than measurement

- That the flag leads the first sample. The flag turned on within 5 ms of the play call and sound cannot leave before the stream runs, but nobody timed the first audible sample. The 250 ms margin before is there for that.
- That the listeners fire as reliably as the probe's polling saw the flag change. The survey also reads the list every 2 seconds, and an "on" it finds without an event drops everything held.
- That Edge, Brave, Arc, Vivaldi and Opera behave like Chrome.
- That a menu bar password manager plays through its own process. An alert sound played for it by a system service would not map to it.

Unit tests drive all of this with a fake watch and an injected clock. Nothing here ran against real Core Audio.

### Private windows on other Spaces

The survey already matched the private marker on ScreenCaptureKit's title for every window on every Space, before looking at any address, so a private window off Space puts its browser in doubt with no Accessibility at all. A test walks the case from the side notes: a private Chrome window on another Space, Accessibility reporting nothing, Chrome's helper starts playing between two surveys, and every sample from 250 ms before that is dropped while the call app's earlier audio is kept.

### Windows that are not pages

- A companion strip raises no doubt by itself: a browser window at most 200 points tall whose top-left corner (within 2 points) and width match another window of the same browser that is at least four times taller. The owner's strips are 158 tall beside 1168, a ratio of 7.4. A real popup that opens exactly on a main window's corner, with its width, and a quarter of its height or less is unlikely, and if Chrome did that, the main window would still be checked.
- A tiny window raises no doubt by itself: a side under 50 points. Chrome's title bar and location bar alone take about 60 points, so no page fits. The old 100 point limit for untitled windows stays, and a titled popup of 90 by 90 still counts, as an earlier decision asked.
- A window with no frame size keeps counting.
- The 320 by 200 window stays in doubt. A popup of that size can show a page, and nothing in its size tells it apart from one.
- A private title still wins over all of this, and so does a blocked address.

### The address memory

`BrowserAddressMemory` keeps, per window ID, the last read Accessibility gave (an address, an internal page or a source view) and ScreenCaptureKit's title at that moment. When a later survey cannot read the window, for example because it moved to another Space, the remembered read is used while the window's current title is not empty and equals the remembered one. It goes through the same private and blocked-site checks as a fresh read. A different title deletes the entry, so the window stays unread even if the old title comes back. An entry goes when its window leaves the window list. Windows never read since Recall started stay unread. Each recording session's survey closure has its own memory, in `LiveSources` and in `recall audio record`.

This weakens fail closed. A blocked page with exactly the same title as the allowed page it replaced would pass, until the window is next read on the current Space. A page that changes address without changing its title, such as some single-page apps, also keeps its old address.

### Status

While a mapped browser is in doubt and quiet, the audio line reads, for example, "Google Chrome has a window that could not be read; system audio is silenced while Google Chrome plays". While it plays: "silenced: Google Chrome is playing and has a window that could not be read". An unmapped browser keeps today's "silenced: a Google Chrome window that could not be read". The per-window lines under it stay. No title or address goes in.

# CPU

## 2026-12-05: First CPU pass, measured offline

The integrated app measured 21.9% of one core over 3 minutes (the average of `ps -o %cpu`, which is a decaying average, with a 194.8% peak that only model work can explain). Nobody could launch the app for this pass, so `RecallBench` (`Tests/RecallBench`, `swift build -c release --product RecallBench`, then `.build/release/RecallBench screen db audio video`; `ax` and `speech` are opt-in) times the pure parts with made-up input. It needs no ScreenCaptureKit, no Keychain and no permission prompt, and prints numbers only.

Four changes came out of it, each small and with the same results as before:

- `TextWalker` and `BrowserURLReader` read an element's role once. Every attribute read is a call into the other app, about 10 us of Recall's CPU and 200 us of wall time on this Mac. Text walk reads per element fell from 3.9 to 3.0 on a 4,000 element tree. The address walk reads the browser's own interface before page content and used to read the role up to five times per element (three checks in the walk, two more when it sorts the children into the interface or the content queue). Now it reads it once and hands it on: 4.1 to 3.0 reads per element when the page gives no address and the walk runs to its 2,000 element cap, 6.8 to 3.1 when it stops at the page address. The node and time caps are unchanged.
- `AudioChunker` gives up its stored chunk before appending, so Swift no longer copies the whole open chunk every 30 ms. 0.7 ms to 0.07 ms of CPU per second of audio.
- `TranscriptionStatusSource` counts pending clips at most every 30 s. The count scans every audio segment and ran on every 2 s screen text tick: 7 ms at 20,000 segments.
- `pendingMoments` walks unembedded rows newest first from the time index and reads a row only to check that it has settled, stopping at the limit. With nothing pending it used to read every moment row through SQLCipher: 333 ms every 30 s at 20,000 moments, now 10 ms. A first version took the newest 16 + 512 unembedded rows and filtered for settled rows afterwards; with more than 512 unsettled rows on top (a clock set back by about 17 minutes) it returned nothing and screen text indexing stopped, so the settle check now happens per row inside the walk.

The bigger costs are Accessibility walks every 2 s whether or not the window changed, browser address walks for every browser window in each 2 s survey (twice in call mode), `SCShareableContent` surveys, and the speech models. Changing those changes what gets captured, so they wait for a profiled run of the real app.

## 2026-12-05: One coordinator for sleep, wake, lock and login

Issue #5 asks Recall to survive sleep, wake, lock, unlock, display sleep, lid close, fast user switching and login. Before this, the app reacted to each notice on its own: sleep stopped the sources in a task macOS did not wait for, wake started them without asking whether the screen was locked, and lock only flipped a flag. Nobody could test the orders that matter, such as a wake that arrives before the unlock.

All of it now goes through `LifecycleCoordinator` in RecallKit, and ARCHITECTURE.md has the table of what each part does on each transition. Choices made on the way:

- Sleep comes from IOKit (`IORegisterForSystemPower`) instead of `NSWorkspace`, because only IOKit lets an app delay sleep. Recall answers when every source has stopped, or after 20 seconds, so it never uses the whole 30 seconds macOS allows. No consent prompt is involved.
- A locked screen wins over wake. The coordinator asks `CGSessionCopyCurrentDictionary` at wake and at every 5-second housekeeping tick. A probe that says locked stops capture at once. A probe that says unlocked has to agree twice before capture resumes, so one stale answer cannot start recording on a locked screen. The `CGSSessionScreenIsLocked` key is not documented by Apple; if it disappears the probe reads "unlocked" and Recall falls back to the notices alone.
- Display sleep counts as away, like a lock. Nobody is looking, and on most Macs a lock follows within seconds. The cost is that a call held with the display asleep is not recorded.
- Lock and another user taking the screen turn call mode off rather than pausing it until unlock. Call mode records other people's voices, and the person who comes back may not want it on. Status says it was turned off.
- The embedding worker stops while away, so its model memory goes back to the system. The speech model does not: the audio recorder keeps its transcription queue running so clips saved at the lock still get transcribed. Unloading it is follow-up work.
- Truncated files reuse the media sweep. A saved clip or segment whose file is shorter than its row says is dropped with its row and counted in `media-lost.log`, the same log that pending rows use. An earlier draft added a separate `CutShortMedia` pass; that was folded in. Files are also synced to disk before the rename that puts them in place, so this case should only follow a power loss.
- The startup retry covers Keychain errors that mean "locked or not ready" (-25308, -25291, -25293, -25294) and nothing else. A wrong key or a missing key still fails at once with its own message.
- Test hooks ride on `control.json`, the file `recall pause` already uses, rather than a new socket or the local server, which may be off. They need `RECALL_TEST_HOOKS=1`, a data folder that is not `~/Recall`, and a Keychain service that is not the default, checked on both sides. A simulated lock is its own away reason, so a real unlock cannot end it.
- The frame keeper used to refuse frames until the wall clock passed the last kept frame's time. After the clock was set back an hour, video stopped for an hour. A frame stamped before the last one is now kept, and an open segment refuses a frame stamped before its start so a new segment begins.

What only a real cycle can show, and how to check it (the exact commands are in the pull request):

- Close the lid for a minute and open it. `log show` should have a sleep line, the note "every source stopped and saved before sleep", then a wake line; `recall status` should show capture away until you unlock and recording after.
- Lock with Control-Command-Q, wait a minute, unlock. `recall debug rows` over the locked minute should print zeros.
- Turn call mode on, lock, unlock. Call mode should be off and status should say why.
- Switch to another user and back. Status should show "another user is active" while away.
- Log out and in with Start at login on and a Keychain that unlocks at login. Recall should be running with no dialog, and `recall status` should show `Start at login: enabled` with the path of the copy you installed. With a Keychain that does not unlock at login, the log should show "the Keychain is not ready yet" lines and then a normal start after you unlock it.
- Ten sleep and wake cycles in a row, then check that new moments keep arriving.

## 2026-12-05: Store repeated screen text once, write nothing in silence, and keep disk use under a budget

Issues #34, #35 and #36.

### Where the bytes went

`StorageBenchTests.simulatedHourOfScreenText` replays a made-up hour through the real `CapturePipeline` and `EmbeddingIndexer`: 20 minutes of editing a document (a word typed into a random paragraph, a word count and an "Edited" clock in the footer), 20 minutes of reading a long page in a browser (scrolls of 2 to 10 lines, a new page every 5 minutes), and 20 minutes of a chat window (a sidebar of 15 conversations with "N min" ages, a clock, a new message about every 30 seconds). That is 1,800 snapshots, one every 2 seconds, and 716 saved moments. Vectors come from a 384-dimension hashing engine, the size of bge-small. `dbstat` splits the file by table. Before this change:

| Table | Bytes after the hour | Share |
| --- | --- | --- |
| `moments` (full text of each moment) | 5.6 MB | 47% |
| `moment_embeddings` (vectors) and its key | 4.4 MB | 36% |
| `moments_fts_data` (keyword index) | 1.9 MB | 16% |
| Total | 12.0 MB | |

Almost every moment repeats the one before it with a line or two changed. `MomentMerge` already folds text that only grows, but a changed clock, a moved cursor or a scroll makes a new moment with the whole text again, and its vectors again.

### Text blocks shared between moments

A moment's text is now split into blocks at line ends, and each distinct block is stored once in `text_blocks`. `moment_blocks` lists a moment's blocks in order. Where a block ends depends on the content: after a line once the block has 64 bytes and the line's FNV-1a hash is divisible by 4, or once it reaches 512 bytes; one line longer than 2,048 bytes is cut at a space. So an edit changes the block around it, and blocks after it line up again at the next content-chosen end. A scroll or a new chat message at the bottom shares every block except one or two at the edges. Joining a moment's blocks gives back its text byte for byte (`blocksJoinBackToTheExactText`).

Search sees the same rows as before. `moments_fts` is still one row per moment, so ranking, snippets, phrase and prefix queries do not change. Its content table is now the view `moment_texts`, which joins the blocks back with `group_concat(... ORDER BY position)` (SQLite 3.44 and newer; SQLCipher 4.20 ships 3.54.1). `MomentStore` writes the index row itself in the same savepoint as the blocks, because a trigger on `moments` fires before the blocks exist. A `BEFORE DELETE` trigger on `moments` removes the index row while the blocks are still there to read. The 16 fixed queries in the bench return the same moments in the same order with the same snippet lengths before and after.

Options I did not take:

- A moment stored as the previous moment plus a diff. Reading a moment walks a chain, and deleting one moment means rewriting the next. Blocks have no chain: deleting is dropping references.
- Indexing blocks instead of moments in FTS5. That would also shrink the keyword index, which is now the biggest part, but a query with two words on different blocks of one moment would stop matching, and ranking would change. The issue asks for the same results.
- Compressing each moment's text. FTS5 needs plain text from its content table, so it would need a custom SQL function on every connection, and it does nothing about repeats across moments.
- FTS5 `detail=column`. Smaller, but phrase queries stop working, and `SearchQuery` turns `ab-cd` into a phrase.

Deleting stays exact. The foreign key from `moment_blocks` to `moments` cascades, and the trigger `text_blocks_release` deletes a block when no moment refers to it any more. With `secure_delete` on, its page is zeroed. `deletingOneMomentKeepsTheTextAnotherMomentStillNeeds` and `deletingTheLastMomentRemovesItsTextFromTheIndexTheVectorsAndEveryPage` check both sides, the second by decrypting every page of `recall.db` and `recall.db-wal`. `moments.rowid` is an `INTEGER PRIMARY KEY`, so `VACUUM` (#72) keeps the rowids that FTS5 and `moment_blocks` point at (`vacuumKeepsSharedTextAndSearchWhole`).

An update (text that grows) writes the new block list under negative positions first, then drops the old positions and renumbers. Dropping first would release a block the new text still uses, and it would be zeroed and written again.

### Vectors shared between moments

The meaning index chunks a moment with the same block rule (target 60% of the model's room, at most the room, 16 chunks at most), so near-duplicate moments give the same chunks. Each chunk's vector is stored once in `embedding_vectors`, keyed by the first 16 bytes of SHA-256 over the model id and the chunk text. `moment_embeddings` rows for new moments carry a `vector_id` and an empty `vector`; rows written before the upgrade keep their own vector, and reads take `coalesce(shared, own)`. Before embedding, `EmbeddingIndexer` asks which chunk keys already exist and sends only the new chunks to the model. The trigger `embedding_vectors_release` deletes a vector when its last row goes, which also covers a model change (`deleteVectors(notFrom:)`). The chunks lost the 200-character overlap the old chunker had, because an overlap moves with the text and would break the sharing.

### Result

| Simulated hour | Before | After |
| --- | --- | --- |
| Database bytes | 12.0 MB | 5.1 MB |
| Per moment | 16.8 KB | 7.1 KB |
| Chunks sent to the embedding model | 5,053 | 1,474 |
| Keyword search results, 16 queries | | identical |

The keyword index is now the biggest part (1.9 MB of 5.1 MB), then shared vectors (1.2 MB) and blocks (0.6 MB). Write time for the 1,800 captures, which includes redaction and change detection, measured three times each on this Mac while other builds ran: before 9.5, 18.4 and 27.5 s, after 9.7, 10.0 and 10.8 s. The fastest runs differ by 2%, and the slow outliers were all on the old code, so the write path is no slower. Each insert does a few more statements (one lookup per block), and writes fewer pages.

The migration is number 6 (`Schema.sharedText`, `user_version` 6); it was written as number 5 and moved when main's embedding queue took that number. It adds tables, a view, triggers, the `vector_id` column and rebuilds `moments_fts` against the view. It rewrites no stored text: moments saved before it keep their text in `moments.text`, and the view returns `moments.text || blocks`, so old and new moments live in one table. `versionFourFileUpgradesInPlaceAndOldAndNewMomentsLiveTogether` builds a version 4 file with the old migrations and opens it.

### No audio while nobody speaks

Before, `AudioChunker` cut the stream into 20 to 30 second chunks back to back and kept a chunk unless its loudest 30 ms frame was under -50 dB. In a normal room nearly every chunk passes, so silence became encrypted audio files, `audio_segments` rows and transcription work.

Now the chunker opens a chunk only on a frame that `EnergyVoiceDetector` calls speech, and it starts that chunk with the last second it heard (the pre-roll), so the first word is kept. A chunk closes after 3 seconds without speech, or at a pause after 20 seconds, or at 30 seconds, as before. A chunk with less than 0.15 s of speech frames is dropped, so a click does not become a file. Audio inside a chunk is never trimmed. The 1 second gap rule stays: a gap ends the open chunk and throws away the pre-roll, so audio before a gap is never glued to audio after it. `recall audio record --keep-silence` keeps the old behaviour.

The energy detector still opens chunks for a door, typing or a fan that just started. The project already depends on FluidAudio, which ships Silero VAD (`VadManager`, a 256 ms window model of about 2 MB downloaded once from Hugging Face like the speech models). Parakeet and the diarizer give no cheap speech signal: Parakeet only says "no words" after a full transcription, and the diarizer costs more than that. So `SileroSpeechCheck` runs on each finished chunk before anything is written. If no 256 ms window reaches a probability of 0.5, the chunk is dropped and the audio line in status counts it ("N without speech not saved"). If the model cannot load or fails, the chunk is kept: a broken check must not lose speech. A delete or pause during the check drops the chunk. The threshold is low on purpose; FluidAudio's own default is 0.85. Nobody has run it on a real microphone yet.

### Nothing written while the screen is idle

The screen path already wrote nothing for an unchanged screen: `ChangeDetector` returns `.unchanged` for the same text, and `FrameKeeper` skips frames that changed less than 0.1%, which covers a blinking cursor and the menu bar clock. The open video segment lives in memory and is saved only when a changed frame or a stop arrives. Two tests now pin this down: an hour of the same window leaves `recall.db` and its WAL the same size (`anHourOfTheSameWindowWritesNothingAfterTheFirstCapture`), and an hour of identical frames keeps one frame and writes no file (`anHourOfAnUnchangedScreenKeepsOneFrameAndWritesNoFile`). The one file that changes while idle is `app-status.json`, which the app rewrites every 30 seconds so `recall status` can tell it is alive.

### Storage budget

`config.json` takes `"storage": {"budgetGB": 50, "deleteOldTextWhenFull": false}`. The default budget is 50 GB on the heavy tier and 20 GB on the light tier. With default retention a busy heavy-tier day is about 1.2 GB of video, so 14 days of it is 17 GB; 50 GB leaves room for months of text and a few weeks of heavy video. The light tier keeps 7 days at about 0.4 GB a day, and 20 GB fits a small disk. These are this Mac's numbers; the light tier is not measured.

After the age rules, the retention job measures disk use and, while it is over the budget, deletes the oldest video, then the oldest audio, through the same delete paths and file removal the age rules use. Text goes only if `deleteOldTextWhenFull` is true, through `deleteRecords`, the same path as `recall delete`, so the scrub and the purge marker work as before. Recording never stops. When the budget is still exceeded, the retention summary says so ("Still over budget ... Recording continues") and `recall status` prints an "Over budget" line saying what the next run will delete or that only text is left.

Database bytes are counted as used pages (`page_count - freelist_count`, which already counts pages still in the WAL), so deleting text counts at once even though the file keeps its free pages for reuse. Vectors are the `dbstat` size of the vector tables and their indexes; text is the rest of the database. Video and audio are the file sizes under `media/video` and `media/audio`. Growth per day comes from the last 3 days (or less, but at least an hour): media from the `bytes` of rows started in that window, text and vectors from the share of moments and transcripts added in it. Sizes print in decimal MB and GB, like Finder.

## 2026-12-05: Addendum to "A browser in doubt silences system audio only while it plays"

A review of PR 32 found two ways the rule could keep audio from a source in doubt, and three places where a timestamp was later than the sound. The rule now holds to one principle. A wrong silence is acceptable, keeping a sample from a doubtful source is not.

### Quiet means seen and quiet

`OutputHistory.isMapped` used to say yes when no process object belonged to the app at all. An excluded menu bar app with no window, or a browser whose sound helper had not registered yet or had exited, then counted as quiet, and anything it played through another process was kept. An app now counts as mapped only when a watched process object is the app's own process or has the app in its parent chain. `CoreAudioOutputWatch` walks the whole chain with `proc_pidinfo`, up to 16 steps, instead of reading only the parent. A matching bundle ID still counts for silencing (its stretches drop audio, and an unwatched one still unmaps the app), but it no longer identifies the app. An excluded app with no window is tracked by the process ID `NSWorkspace` gives for it, not by its bundle ID. Without an identified process it silences everything, as it did before the rule.

### Every app in doubt during the held span counts

Held audio used to be released against the stretches of the apps in doubt at release time only. If a private window played, its stretch was not yet known or not yet applied, and the window closed before the next survey, that survey found no doubt and released the private samples. The input now keeps each app that left the guard list, with the time it left, for as long as any held audio or the longest hold reaches back that far. Drop ranges come from current and former guards. The survey also reads the process list on every pass, not only when something is in doubt, so a former guard's stretches stay current. The window event mark stays.

### Start times

- A stretch reported by a listener event starts at the start of the last read that saw that object quiet. If the object was not in the list at the last read, it starts at the start of that read. Reads are stamped before Core Audio is asked, so a busy audio daemon only widens the stretch.
- A listener event whose read shows the flag off, with no open stretch, means the flag went on and off unseen. The rule from the review was to start that pulse at the last quiet read. That is not enough: the event can arrive after an unrelated read has already seen the flag off again, so the pulse can lie before that read. The pulse now starts at the beginning of time, which drops everything held. A test walks that order.
- A list change event, and any event whose read fails, adds a stretch that belongs to no app and also starts at the beginning of time. It drops everything held and silences until a survey settles it, but only while an app is in doubt. A process can appear, play and go between two reads, and nothing ties it to an app. A list change seen only by a survey's own read starts at the previous read, since the object did not exist before it.
- When a guard is unmapped, the listener now drops everything held instead of only the known stretches.
- Events that arrive before the filter exists are recorded. The history exists before the watch starts. After the first survey the input checks the guards once more before it starts the stream, in case an event landed between the survey's read and the filter.
- Stretches are forgotten only once they were settled before the oldest held sample, or before the longest hold, whichever is earlier.

### Other changes

- `BrowserAddressMemory` is used only for a window that is not on screen. When a window on the current Space cannot be read, its entry is deleted.
- `CaptureFilterPlan.appLeftOutWindowIDs` was set and never read, so it is gone.

### What still gets through

- A pulse whose listener event never arrives and that no read catches. That needs Core Audio to lose a notification.
- Sound an excluded or in doubt app hands to a shared service (the system sound server, a WebKit process parented to launchd) while its own identified process is quiet.
- A private window that opens, plays and closes between two surveys with no window event. This predates the rule.
- A sample delivered more than the longest hold after it was captured.

All of this is driven by unit tests with a fake watch, late and missing events and an injected clock. None of it ran against real Core Audio.

## 2026-12-05: Private browser windows are judged by their Accessibility title

A real run with Recall recording saved a Chrome Incognito window in the video. It was a second Chrome instance started with `--incognito` in the background, 900 by 400, showing a plain http page, and never in front. The text side saved nothing and the status said nothing. It happened twice.

### The cause

The window name macOS gives through the window server (`kCGWindowName`, and ScreenCaptureKit's `SCWindow.title`, which reads the same field) is only the page title for a Chrome Incognito window. A probe on a throwaway Incognito window measured a 10 character window list name, equal to the page title, and a 38 character Accessibility title, the page title followed by " - Google Chrome (Incognito)". The video plan tested the private markers against the ScreenCaptureKit title only (`screenWindows()` in `SCShareableContent+Plan.swift`, then `CaptureFilterPlan.make` and `ScreenPrivacy.reason`). `BrowserWindowAddresses` read the window's address through Accessibility, the address was allowed, and the plan kept the window. A private window in front was left out only because the front window check reads the Accessibility title. The audio survey had the same hole: a private window on the current Space with an allowed address raised no doubt. This is older than today's work.

The same fact broke the twin matching. `BrowserWindowAddresses` pairs Accessibility windows with ScreenCaptureKit windows by frame, and windows with the same frame by title equality. For Chrome the two titles are never equal, so same-frame twins were always unread. That failed closed, but it was wrong.

### The rule

- `BrowserWindowReads.accessibilityTitles` keeps, for each ScreenCaptureKit window matched to an Accessibility window, that Accessibility window's own title. A title that contains a private marker makes the window private. Tor Browser windows are always private, because Tor puts no marker in its titles and every Tor window is a private window.
- Titles pair when the Accessibility title equals the window list title, or starts with it followed by " - ", an em dash or an en dash with spaces. The window list title must not be empty. One-to-one pairing is still required, so two windows that could take the same Accessibility title stay unread.
- A browser window is in the video only when this survey read it through Accessibility as not private and not blocked: it is on screen, its address was read, every matched Accessibility title is non-empty and free of private markers, and the site is allowed. Everything else of a browser is left out by window ID: a private title in either list, a blocked site, no address, an internal page, no Accessibility title, a window Accessibility did not list, a walk that hit its limit, a survey that ran out of time, no Accessibility permission, and every window not on screen. The size rules for companion strips and tiny windows only decide what the status reports. They never put a window in the video.
- The audio survey counts a window as private when its matched Accessibility title is private, even with an allowed address. That sits beside the existing rule and changes nothing else.
- `BrowserAddressMemory` remembers a read only when the Accessibility titles were read too, and gives them back with the read. A window that was private when it was read stays private on another Space. The video never uses the memory, and leaves every window that is not on screen out anyway.

### New windows between surveys

`CaptureGate` already drops a frame when the window list shows a browser window the plan did not clear, so a new window is never kept while it is on screen and unaccounted for. Three holes were left. A filter change takes effect a moment after `updateContentFilter` returns, and frames from that moment passed the gate because the plan already listed the window as left out. A page that turned into a blocked site without changing its title stayed in the video until the next survey. And a failed filter update was ignored.

Now every frame waits in memory (`FrameHold`, behind `HeldFrames`) after the gate and before `FrameRecorder` sees it. A survey that started at time S and found nothing new releases every held frame captured by S. A survey whose plan leaves out a window the previous plan did not (`CaptureFilterPlan.tightens(from:)`) drops every held frame and every frame captured before the new filter was applied plus 2 seconds. A window-created event or a browser launch (`BrowserWindowEvents`, the same watcher the audio side uses) asks for a survey at once and drops every frame captured from 1 second before the event until the filter from a survey that started after the event is in place. A filter update that fails drops everything held, keeps the gate closed and leaves the old plan, so the next survey tries again. The hold keeps at most 10 seconds of frames per display and 256 MB; past that the oldest frames go. Pause, stop, lock and quit drop what is held.

The frames are copied out of ScreenCaptureKit's buffer pool before they wait, so the stream never runs out of buffers. `FrameRecorder` now buffers 16 frames instead of 2, because a survey releases several at once.

### What it costs

The tests drive the hold with a made-up clock: frames once a second, surveys every 3.5 seconds (the 2 second timer plus 1.5 seconds of address reads, the worst case), and two window events in 60 seconds. A frame waits about 3.2 seconds on average and 4.86 at most, and 52 of 60 frames are kept. A new window that turns out to be allowed costs 2 frames (the 1 second before the event and the survey after it). A new private window costs 6: what was held since the last survey, the event's frames, and 2 seconds after the new filter. The worst wait is 2 seconds plus two surveys, about 5 seconds. At the heavy tier's 1 frame a second on a 3024 by 1964 picture, a held frame is about 8.9 MB, so the hold uses about 45 MB at most.

The last 2 to 5 seconds before a stop are lost, because nothing has checked them.

### Measured and inferred

Measured on a real Mac: only the Chrome Incognito title shapes above, from the lead's probe. Inferred from browser strings and not checked: Chrome with a profile (" - Google Chrome - Work"), Edge InPrivate ("InPrivate" somewhere in the title), Brave ("(Private)"), Firefox (the page title, an em dash and "Mozilla Firefox Private Browsing", in both lists), Safari (the page title in both lists), and Tor (the page title, an em dash and "Tor Browser"). If Safari puts no marker in a private window's title, a Safari Private window on the current Space is still recorded. The 2 second settle copies the time the audio run measured for ScreenCaptureKit to apply a filter. Nobody measured it for video.

### What still gets through

- A window that opens and is captured, and closes again before both the gate's window list and the next survey see it. The gate lists windows when each frame arrives, a few milliseconds after capture, so that window lives for milliseconds.
- A private window whose Accessibility title has no marker in any language Recall knows.
- Safari's picture in picture, which `PIPAgent` draws, not Safari. It is not a browser to Recall, so its window is kept unless its title has a marker.
- A page in a cleared window that turns into a blocked site and back between two surveys without changing its window title.

## 2026-12-05: Sleep and lock hardening after review

A review of the sleep, lock and login work found one way it could record on a locked screen and four smaller faults. What changed and why:

- A probe that cannot tell never clears a lock. Before, a missing session dictionary or a missing `CGSSessionScreenIsLocked` key read as "unlocked", and two such probes undid a real lock within about 10 seconds. Now only an unlock notice, or a probe where the key is present and false and the user is on the console, clears it. I checked the key on this Mac with the screen unlocked: it is absent, not false. So in practice the probe never clears a lock and a missed unlock notice leaves Recall stopped until the next unlock. That is the side to fail on.
- Unlock notices come through the distributed notification center, which any local process can post to. An unlock notice that arrives while the probe still reads locked is held, not obeyed, and the lock clears once the probe stops reading locked. Without this, a stray notice resumed recording on a locked screen until the next 5-second check put the lock back.
- Retries at login cover -25308 (interaction not allowed), -25291 (not available) and -25294 (no such keychain). -25293 is what the Keychain returns when someone chooses Deny, so retrying it could raise the same dialog eight times. Every retry reads with `LAContext.interactionNotAllowed`, which replaces the deprecated `kSecUseAuthenticationUIFail`. The retry note is cleared when the retry gives up, so status no longer says "try 8 of 8" next to the error.
- Each source gets 10 seconds to stop, half the sleep deadline. A source still stopping after that is left to finish, skipped by later applies and stops, and started again once its stop returns. Before, one hung stop blocked the queue for good: wake never restarted anything while status said "recording", and every later sleep waited the full 20 seconds. Status now reads "recording" only after the sources report that the start ran.
- Call mode now ends on every way into a locked or switched session, including a lock found by the probe at wake or by the 5-second check. Before, only the notices ended it, so system audio could come back on its own after unlock.
- Display sleep stops screen text and video only. The microphone and system audio keep going while the display sleeps and the session is unlocked, so an audio-only call with the display off is recorded. This reverses the earlier choice in "One coordinator for sleep, wake, lock and login". Lock, screensaver, another user and a dark wake still stop everything, and the meaning index keeps running through display sleep. `AwayGate` now tells the two kinds apart, and its change check looks at both, so a lock that lands while the display sleeps still reaches the audio.
- A dark wake (Power Nap) can deliver IOKit's power-on message with the display and the user absent. The code cannot read IOKit's capability bits through a public header, so it uses what it can read: `CGDisplayIsAsleep` on the main display at wake. If the display reads asleep, or the state cannot be read, the wake counts as away ("awake without the display") and nothing that records runs. The display waking, or a later check that reads it awake, ends it. A headless Mac or one whose main display reads asleep after a real wake would wait for that check; that has not been seen and needs a real run.
- A lock that lands while the sources are starting at wake now reaches each source as soon as its own start returns, instead of after every source has started. Before, the microphone could run for the seconds the video stream took to start.
- A local server stopped while its listener was still opening could end up listening anyway. Opening now happens one at a time, and a listener that finishes opening after a stop is closed at once.
- The test hooks' default-folder check compares resolved paths, the item identity when both exist, and the spelling without case on a case-insensitive volume, so `~/recall` counts as `~/Recall`. If the volume cannot be read it assumes case-insensitive, which refuses more.

Still open: a source whose stop hangs keeps whatever it was doing, including a microphone, until its stop returns. Its own gate checks (frames and screen text ticks read the away state directly) still drop what it captures, but the audio recorder has no such check. A real run should confirm the probe key behaviour above, the display reading during a dark wake, and that a real unlock is not held back by the probe lagging the notice.

## 2026-12-05: Addendum to "Private browser windows are judged by their Accessibility title"

A review of that fix found five gaps. Two of them could put a private window in the video or stop the video for good, so they were fixed before PR 32 merged. The rule behind every choice here: leaving a window out by mistake is acceptable, recording a private window is not.

### Browsers that are not on the list

The fix only helped browsers on `BrowserURLReader.browserBundleIDs`. Every other app was checked against the ScreenCaptureKit title, which for a Chromium window is the page title alone, so an unlisted Chromium fork brought the original leak back. The window-created watcher had the same gap.

`BrowserDetection` now decides whether an app is a browser, in this order:

1. Its bundle ID is on the list, or on `ScreenPrivacy.alwaysPrivateBundleIDs` (Tor Browser and now Mullvad Browser).
2. It is an Electron or CEF app: its bundle has `Contents/Frameworks/Electron Framework.framework`, `Contents/Frameworks/Chromium Embedded Framework.framework`, `Contents/Resources/app.asar` or `Contents/Resources/app`. These embed Chromium but are not browsers. The app's kind is "embeds Chromium" and the rule stops here, even when the app registers for http or https.
3. It is a Gecko app: `Contents/MacOS/XUL` or `Contents/Frameworks/XUL.framework`. Thunderbird is the one exception.
4. It is a Chromium browser: some framework under `Contents/Frameworks` holds `chrome_100_percent.pak` in `Resources` or `Versions/Current/Resources`. Chrome keeps it in "Google Chrome Framework.framework", Edge in "Microsoft Edge Framework.framework", and so on.
5. Its `Info.plist` lists `http` or `https` under `CFBundleURLTypes`, which is how a WebKit browser such as Orion or SigmaOS registers as a web handler. LaunchServices reads the same key.

Each answer is cached per bundle ID and bundle path, and each process's bundle path per process ID and bundle ID, so one survey costs a dictionary lookup per app after the first. All of it is file reads inside the app bundle. Nothing is launched. `screenApps()` sets `ScreenApp.kind` from this. The video plan, the audio survey, the exclusion check, the front window check, the text reader and the window-created watcher use it, so a browser that launches after Recall is watched too.

Why app.asar and not the framework name. On this Mac, ChatGPT.app (`com.openai.codex`) is an Electron app whose framework is called "Codex Framework.framework", and it registers for http and https. A rule on the framework name or on http registration alone would call it a browser and leave all its windows out. Every Electron app checked here (Slack, Discord, Claude, Cursor, Notion, Obsidian and ChatGPT) ships `app.asar` or `Resources/app`. Chrome and Tor Browser do not.

What the rule misses:

- A browser built on Electron, such as Min, is "embeds Chromium", not a browser. Its windows are kept unless their Accessibility title has a private marker or cannot be read (next section).
- A WebKit browser that does not register for http or https and is not listed.
- A Chromium browser that keeps its framework outside `Contents/Frameworks` and does not register for http or https.

What it leaves out by mistake: an app that registers for http or https without being a browser, such as a browser picker, and any Gecko app other than Thunderbird. Their windows are left out of the video unless an address is read.

Added to the list, with the Homebrew cask that names each ID: Comet `ai.perplexity.comet` (inferred from the cask's zap paths), ChatGPT Atlas `com.openai.atlas` (the cask's `uninstall quit`), Thorium `org.chromium.Thorium` (inferred), Helium `net.imput.helium` (inferred), Yandex Browser `ru.yandex.desktop.yandex-browser` (`uninstall quit`), SigmaOS `com.sigmaos.sigmaos.macos` (inferred), Ungoogled Chromium `io.ungoogled-software.ungoogled-chromium` (`uninstall quit`), Opera Air `com.operasoftware.OperaAir` (inferred), Mullvad Browser `net.mullvad.mullvadbrowser` (`uninstall quit`), LibreWolf `io.gitlab.librewolf-community.librewolf` and `net.librewolf.librewolf` (inferred), and Waterfox `net.waterfox.waterfox` (`uninstall quit`). The casks live at `formulae.brew.sh/api/cask/<name>.json`. "Inferred" means the ID appears only in preference and saved state paths. Floorp and Opera Neon had no ID to cite and are left to the bundle rule.

### Every other app's Accessibility title

Browser detection can miss, so the survey now also reads the Accessibility title of every included app's normal on-screen windows (`WindowTitleReads`): on screen, window layer 0 to 3, at least 100 points on each side. It reads the app's window list and each window's title, position and size, and pairs them with ScreenCaptureKit windows by frame or by title. A window is left out when a paired title has a private marker. An Accessibility window with a private marker that pairs with nothing leaves out every normal on-screen window of that app, since Recall cannot tell which one it is. A window of an app that embeds Chromium whose title could not be read is left out too, and the status names it as a window that could not be read. For any other app an unread title keeps the window, because failing closed there would drop most of the screen whenever one app is slow to answer.

These reads come first and stop after 250 ms. The browser address reads that follow keep the same 1.5 second deadline as before, counted from the start of the title reads, so the survey takes no longer than it did. Each call has the 0.25 second Accessibility timeout, so one app that does not answer can use up the 250 ms. The title pass does not set `AXManualAccessibility`, which would make Electron apps build their whole web tree.

Measured on this Mac with a standalone probe that makes the same calls (the app was not running, and the probe printed only counts and times): 1 app had a normal on-screen window, 4 Accessibility windows were read, and the pass took 0.8 ms median and 22.4 ms at most over 20 runs, the first run being the slow one. A busy desktop with 10 apps and 30 windows was not measured. At about 0.2 ms a window it would be some 6 ms, well inside the 250 ms cap.

### A failed filter update stopped the video for good

`refreshOnce` closed the gate, and on a failed `updateContentFilter` dropped the held frames and returned. If the next survey found the same plan as the last applied one, nothing reopened the gate, so the video stopped without a word, and two displays could sit on different filters.

`FilterSync` now tracks the plan each display's stream is on. A survey updates only the streams that are behind the new plan. Until every stream is on the same plan the gate stays closed, held frames are dropped, and the status says "the screen filter could not be updated, retrying". It retries after 0.5, 1, 2, 4, 8 and then every 15 seconds, and the 2 second survey timer does not retry sooner. Once every stream agrees, the gate opens, even when that plan equals the last one. A filter that never updates keeps the video stopped and the status says so.

### The frame hold uses the monotonic clock

`FrameHold` compared wall clock times, so a clock step back could release a frame under a survey that started before the frame was captured. Each frame now carries `heldAt`, a `ContinuousClock` instant taken with its wall clock time, and the hold, the surveys and the window events use only that. The saved timestamp is still wall time.

### Audio requires a title read as not private

The audio survey raised doubt only for a private title, so a window with an allowed address and an empty or missing Accessibility title cleared. Now a window that was read, by address or as a browser's own page, still raises doubt unless its titles were read as not private, as the video requires. `BrowserWindowAddresses` also no longer reads a lone window's address through the only Accessibility window at its place when the titles do not match. It keeps that Accessibility window's title, so a private marker still counts, and the window counts as unread.

### Released frames are no longer dropped silently

A survey releases its held frames at once, into a buffer of 16. With more than one display and a slow survey, older frames went without a count. `FrameInbox` now holds as many frames as the hold can release at once (`HeldFrames.capacity`, at least 16, for the active displays when recording starts), counts what it still drops, and the status adds "N frames dropped because saving fell behind".

### Notes on the earlier section

- The 45 MB figure is for the heavy tier's reduced scale. The hold's limit is 256 MB.
- The Dock draws the thumbnail of a minimized window, and the Dock is recorded, so a minimized private window's thumbnail can reach the video. This is a known limit.

### Where frames go, and why the video kept nothing

A real run at c8027d3 kept 0 frames for five minutes while the filter plan sat unchanged. The status had no other note, so frames never reached the recorder: they were refused by the gate, dropped by the hold, or never released. Nothing counted them, so the run could not say which.

The hold only releases a frame once a survey that started after it has finished. It kept the newest frames and threw away the oldest when full, and it holds about 10 seconds of frames. A survey that takes longer than that releases nothing, since every frame captured before it started has already been thrown away, and it says nothing. The title pass added in d48270e made that likely. `AXWindowTitles.all` read every window of an app before checking the deadline again, and only the app element had the 0.25 second Accessibility timeout. The window elements had the system default of several seconds, so one busy app, for example the one running a call, could hold a survey for far longer than 10 seconds.

Three changes:

- Every element derived from an app element now gets the 0.25 second timeout (`AXElementNode.bounded`), and the title pass checks its deadline before each window, not only before each app.
- When the hold is full it drops the newer frame of the closest pair instead of the oldest frame. A slow survey now releases sparser frames from before it started instead of none.
- A ledger counts frames received, held, released and dropped by reason. The visual log category gets at most one line a second, counts only, and `recall status` shows the totals and how long the last and longest surveys took under the visual record line.

### App churn no longer closes the gate

Helper processes come and go every few seconds, and each one changed the plan's app list, so each survey updated the stream filter with the gate closed. Every frame refused in that time asked for another survey, which usually found another app list.

`CaptureFilterPlan.streamChange(from:)` now sorts a new plan into three kinds against the plan the stream is on. It tightens when a window is newly left out or an included app becomes left out. It widens when an app is added or a window is let in. Otherwise the stream filter is already right, for example when an app quit. Only a tightening update closes the gate, drops held frames on failure and waits 2 seconds. A widening update gives the gate the new plan first, then updates the stream with the gate open, since a wider filter cannot show anything the survey left out. A plan whose stream filter matches what is shown only goes to the gate. A frame refused because the filter is changing no longer asks for a survey. Only a window the plan has not judged does.

### The front window check judges the window that is in front

The recorder asked the frontmost app for its focused window. With a system dialog up, macOS can still report the browser behind it as frontmost, and its focused window was the private one, so frames stopped although the filter already left that window out.

The check now takes the first normal window, layer 0 and at least 100 points on each side, from the on-screen window list, which is ordered front to back, and skips Recall's own windows. It judges that window's app, and reads the Accessibility window at the same place. If the filter the frame was captured with already leaves that window or its app out, the frame passes. Each held frame carries that filter.

### Other apps' sound processes no longer drop held system audio

Three real runs in call mode with Chrome in doubt saved no system audio while another app played a clip. Status said Chrome was mapped and quiet. The cause was in `OutputHistory.record`. Since d6647ab, any change to Core Audio's process list, from any app, added a stretch tied to no app. A `.list` event's stretch started at the beginning of time. Every guard counted that stretch as its own playback, so each change dropped all held audio and silenced the stream until a survey that started after it. Process objects appear and disappear for many reasons that have nothing to do with the browser: short-lived clients, the player itself, helpers of other apps. When they change about as often as the 2 second survey runs, no sample is ever released.

A list change is now tied to the objects that appeared or went away, from the last read to this one. Those stretches only count for a guard that owns the object, by process tree or bundle. The stretch stays tied to no app when an object's owner cannot be read (process id 0 or 1), and when a `.list` event arrives with no visible change, since a client could have come and gone between reads. Both now start at the last read, not at the beginning of time, so they drop what was held since that read and no more.

`otherAppsAudioProcessesComingAndGoingDoNotDropAudioWhileABrowserIsQuiet` feeds that input through `AudioRecorder`, `SystemAudioInput` and `OutputHistory` with a fake process list: a quiet browser helper, a player that is running, and another app's object that appears and goes away every second, with a survey every 2 seconds. Before the change it saved 0 of 200 pieces. After it, all 200.

### Counting where held system audio goes

The failing runs could not say whether system audio never arrived, was dropped in the hold, or was released and lost later. `AudioHoldLedger` now counts seconds of system audio received, released and dropped, with one reason per drop: guard playing, list change, read failed, pulse, window event, survey loud, survey failed, silenced by a rule, filter settling, hold full, away and stopped. A stretch in `OutputHistory` carries the reason it was added for, so a sample dropped because it overlaps a stretch is counted under that stretch's reason. Audio that arrives while the filter is silenced is counted under the reason the filter was silenced.

The audio log category gets at most one "system audio hold:" line a second with the counts since the last line. `recall status` shows the totals since call mode started, and how much is held now, as a detail line under the audio line. Both hold counts and durations only.

### Status says when system audio saves nothing, and which rule silenced it

The failing runs showed "system recording" for ten minutes while nothing was saved. The audio line now reads "system saving nothing (...)" when call mode has run for at least 30 seconds and none of the system audio received in the last 30 seconds was released. The reason is the drop reason with the most seconds in that window, "no system audio arrived" when nothing came from the stream, or "nothing released yet" when audio is held but no survey has released it. The survey's own note follows the reason.

When a guard silences everything because its sound process cannot be mapped, the note names the app, the rule and what is missing, for example "silenced: com.example.vault is excluded and has no window, and its sound process has not been seen". The other two endings are "its sound process cannot be watched" and "sound processes cannot be read". Browser names and bundle IDs only, never a title or address.

## 2026-12-12: A setting to record private browser windows

Harsha is fine with private windows being recorded on his Mac, and the private-window rule was the cause of the largest loss in call mode: a Chrome window on another Space cannot be read, might be private, and so silenced all system audio whenever Chrome played sound. `"recordPrivateWindows": true` in `config.json` turns the rule off. The default stays false, so nothing changes for anyone who does not set it.

### What the setting gates

The flag lives on `ExclusionList`, which every privacy decision already receives.

- `isPrivateWindow(title:)` answers false. That removes the title-marker check from screen text, from the video plan for browsers and other apps, from the front-window check and from the audio survey.
- Tor Browser and Mullvad Browser are no longer treated as always private. Their bundle ids can be added to `excludedBundleIDs` to keep them out, which works in both modes.
- A browser window whose address was read no longer also needs an Accessibility title. The title was required only to rule out a private window.
- Ordinary apps skip the title pass. It existed only to find private-marker titles, and it kept an app's windows out of the video until they had been read once.
- In the audio survey, an unread browser window that is not on screen is no longer a doubt.

### What stays the same in both modes

Excluded apps are left out of text, video and audio. Blocked sites are checked from the address wherever it can be read, private windows included. A browser window on screen whose address could not be read is left out of text and video and still silences system audio while that browser plays. Without the Accessibility permission, or when the window list cannot be read, system audio stays silenced: nothing could be checked at all, so that case stays closed. Redaction, the frame hold, held system audio and the surveys are unchanged.

### The cost, stated plainly

With the setting on, a blocked site that plays sound in a window Recall cannot read, such as one on another Space, is recorded while call mode is on. Screen text and video are not affected, because such a window is not on screen. The narrower choice was taken on purpose: an unread window that is on screen still silences audio, since there the address check usually succeeds one survey later.

### What it saves at run time

The title reads for ordinary apps were most of the Accessibility calls in a survey, and they caused the "window not judged yet" frame drops for those apps; both go away when the setting is on. The surveys, the frame hold and held system audio stay, because they also protect blocked sites and excluded apps and the default list has 31 blocked sites. Frame lateness is therefore unchanged. Removing the hold would need the blocked list to be empty as well, and is not part of this change.

### Status

`recall status` prints "Private windows: recorded" or "Private windows: left out" from `config.json`, and adds a line when the running app still has the other value because it has not been restarted. The Recall menu shows the same words, and `recall config` lists the mode.

## 2026-12-05: Per-window Accessibility records and the V-1 to V-5 review follow-ups

### One record per window instead of reading every window every survey

The title pass and the browser address pass read every included app's windows on every survey, every 2 seconds. That woke every app's main thread each time, cost more than a hundred Accessibility calls, and when one app was slow it always ran out the clock for the same apps behind it.

`WindowRecords` now keeps, per ScreenCaptureKit window ID, the last Accessibility read: the Accessibility titles, the page for a browser window (an address, an internal page or a source view), ScreenCaptureKit's title and frame at that moment, and when it was read. The private mark is worked out from the stored titles against the exclusion list each time, so a changed exclusion list applies at once. A survey reads only:

- windows with no record,
- windows whose ScreenCaptureKit title or frame changed since their record,
- the oldest record, and up to one more of the same app, in turn.

Apps are read in order of when they were last tried, so an app that ran out the clock goes to the back and the others are read first next time. The time caps stay as they were: 0.25 seconds for the title pass and 1.5 seconds for the whole survey. Records go when their window leaves the window list, and all of them go when the visual record stops.

What a record may do:

- It clears a window only if it was a positive read and ScreenCaptureKit's title still matches. A changed title makes the window unread at once, even before it is read again.
- A read that completes and finds nothing deletes the record. A read that did not happen, because time ran out or the app's window list could not be read, keeps it.
- A frame change makes the window due for a read but keeps the record, since the title is what the private check uses.
- Only browser windows that are on screen and could show a page are read. Off-screen browser windows are left out of the video anyway.

Window events from browsers carry no window ID, so an event cannot name a window. A new window has no record, so the survey the event starts reads it first.

A rebuilt plan with the same windows and the same records is equal to the last one, so `FilterSync` returns `.unchanged` and neither the stream nor the gate is touched. `aRebuiltPlanWithTheSameWindowsAndRecordsLeavesTheStreamAndGateAlone` runs the second survey with no time at all and gets the same plan.

The audio survey's memory for windows on another Space (`BrowserAddressMemory`) is now `WindowRecords.recall`, the same record type with the same rule: a remembered read is used only for a window that is not on screen, while its title is unchanged, and never for the video. Its tests are unchanged apart from the type name. The audio survey and the video survey each keep their own records.

Measured with fake Accessibility windows in `aDeskWithNothingChangingCostsAFewAccessibilityCallsPerSurveyAfterTheFirst`: 12 apps and 40 windows, 10 ordinary apps with 32 windows and 2 browsers with 4 windows each, one of them off screen. A call is one Accessibility round trip, counted as 1 for an app's window list plus 3 per window (position, size and title) for an ordinary app, and for a browser 2 (turning on web accessibility and the window list) plus 4 per window (position, size, title and minimized). A page walk is the address-bar search in one browser window, which costs tens of calls on its own.

| | Calls per survey | Page walks per survey |
|---|---|---|
| Before, every survey (run at c75c458) | 142 | 8 |
| After, first survey | 142 | 6 |
| After, nothing changing | 28 to 31, mean 28.75 over 16 surveys | 2 |

So about a fifth of the calls and a quarter of the walks, and every ordinary app is read once in 10 surveys instead of every survey. These are counts against fakes, not CPU time. The real cost per call needs the benchmark run listed in the PR.

### W2: an ordinary app's unread window is held out of the video

Before, only apps that embed Chromium had an unread window left out. Any other app's window was kept, because failing closed meant dropping most of the screen whenever one app was slow. With records, a window is read once and then trusted until its title changes, so the cost is paid once per window. Now every included app that is not a browser works like this when Accessibility is granted: a normal on-screen window with no positive record is left out and the status names it as a window that could not be read. The plan lists the windows it cleared, with their titles, in `clearedWindows`. The gate refuses a frame when a normal window of such an app is on screen and the plan has not cleared it under its current title, and asks for a survey. Menus, tooltips and other windows that are not normal size or layer are not read and not held. Without Accessibility the window-list title alone decides, as before, since holding everything would leave no video at all.

The deadline check inside `AXWindowTitles.all` that the review also asked for was already in place at c75c458.

### W1: the text path knows a detected browser

`ScreenSnapshot` carries `isBrowser`, set by `AccessibilityReader` from `BrowserDetection`, and `CapturePipeline` passes it to `ScreenPrivacy.reason`. A detected but unlisted browser without a readable address now saves nothing, like a listed one.

### W4: no surveys while a failed filter update waits

`FrameFlow.maySurvey` is false while the filter is failing and its retry time has not come. `ScreenCaptureFrameSource.refreshOnce` returns at once then, so frames refused in that time, window events and the 2 second timer no longer run surveys back to back. The retry task still runs the survey when the wait ends.

### W5: a survey that outlives a stop and start

`FrameFlow.surveyed` already threw away a survey's result when the session changed during it. The test for that race found one more write: `FilterSync` handed its target to the gate after the stream update returned, so a survey from before a stop and start could put its old plan on the new session's gate. `CaptureGate.reset` now counts up a generation, and `FilterSync` passes the generation it started with, so a late update is ignored.

### W8: the browser detection cache sees app updates

The bundle inspection cache key now includes the modification time of the bundle's `Contents/Info.plist`, so an app updated in place is inspected again.

### Visual status says when no frames arrive

`FrameLedger` keeps when the last frame arrived and when the stream started. When a display is awake (`CGDisplayIsAsleep` on the online displays) and 20 seconds pass with no frame, the visual record line starts with "no frames from macOS for N s" instead of "recording". A still screen can send few frames, so the wording states the fact, and nothing restarts the stream because of it.

### Left for later

- W6, a config list to treat an app as a browser or not and a "treated as a browser" note in status, touches the config file format, the shared `BrowserDetection` and both status lines. It is listed under known limits.
- W7, browsers built on Electron, is issue #95 and a known limit.

## 2026-12-10: Web searches come from saved page addresses

`get_web_searches` and `GET /v1/searches` list what someone typed into a search site, so an assistant can see what they have been looking into without reading whole pages. Recall already saves every browser address, so this needs no new capture. `WebSearch` in RecallCore knows each site's host, results path and query parameter, such as `q` on `google.com/search`. A host covers its subdomains, and Google counts on every country domain, such as `google.de` and `google.co.uk`. A space typed as `+` is turned back before the percent escapes are decoded, so `%2B` stays a plus. A `%` that does not start an escape, as in `100%`, stands for itself, and the escapes around it are still decoded. It is escaped as `%25` in the whole address before `URLComponents` reads it, because `URLComponents` re-escapes every `%` in the query once it meets one stray `%`, which left `caf%C3%A9` undecoded. Google's country domains must end in `com`, a two-letter country code, or `cat`, Google's one three-letter regional domain, so `google.evil` does not count. Capture also redacts the address in its decoded form (see the entry on decoded URLs below), and the decoded words still go through the redactor again before they are shown. Each search shows once, newest first, compared without case. The scan reads only `url` and `timestamp` for the 5,000 most recent distinct addresses in the range, and the answer is at most 100 short entries, so it stays small for the assistant.

## 2026-12-10: Recent activity lists windows, not text

`get_recent_activity` and `GET /v1/activity` answer "what is the user working on" in a few hundred bytes: one entry per app, window title and page address, with the first and last time it was seen, newest first, and no screen text. An assistant calls it first and reads text through search or the timeline only where it needs detail, so a vague question does not pull pages of raw text into its context. Grouping by app, title and address in SQL keeps the work in the database. A window counts when its moment overlaps the range, the same test the timeline uses, so a page that started before `since` and kept growing into it is listed. That test can only bound the end of the range with the `moments_by_time` index, so like the timeline it reads every moment that started before `until`.

## 2026-12-10: URLs are also redacted in their decoded form

A page address keeps the user's typing percent-encoded, with `+` for spaces, so `?q=4111+1111+1111+1111` or `password%3A+hunter2` hid a card number or a password from rules written for plain text. `Redactor.redactURL` redacts the address as it is, then decodes that result and redacts it again. The escaped pass comes first because decoding turns `+` into a space and `%26` into `&`, which would end a URL secret such as `pwd=my+secret+phrase` early. When the decoded form holds a secret, the redacted decoded form is stored, because masking only the escaped form would leave the secret behind. Every other address is stored exactly as it was, escapes and all. The decoding is done by hand, not with `removingPercentEncoding`, because that gives up on the whole address at one stray `%` or a cut escape such as `%C3`, and `?q=4111+1111+1111+1111&off=100%` was then stored unmasked. A `%` that does not start an escape is kept, and bytes that are not UTF-8 become a replacement character. The address is decoded and redacted up to three times, so a doubly escaped secret such as `%253A`, common in a `next=` address inside another address, is caught too. This replaces the line in the web searches entry above that said such a card number is stored as it is.

## 2026-12-10: `recall mcp` on an empty folder does not reopen the database later

When `recall mcp` starts before Recall.app has recorded anything, it opens nothing and every tool answers that nothing had been recorded. It does not look for the database again on later calls. Opening the database later would need the Keychain key, and could race with Recall.app making that key and the files, which the entry on the duplicate Keychain key above shows is easy to get wrong. A new assistant session starts a new `recall mcp`, so the fix for the user is one restart. The answer names the data folder it looked in, so a wrong `RECALL_DATA_DIR` shows up as a folder the user does not expect instead of a plain "nothing recorded". The folder is shown in double quotes, so a stray space at the end of `RECALL_DATA_DIR` is visible, and control characters and line or paragraph separators in it are written as `\u{A}` and the like. The folder name is the user's own setting, but it goes into text a model reads, and a newline in it would otherwise start what looks like a new line of the answer.

## 2026-12-10: The Connect to Claude command puts the server name before `-e`

The "Connect to Claude…" menu item builds `claude mcp add --scope user recall -e 'RECALL_DATA_DIR=...' -- '<path to recall>' mcp`. In `claude mcp add`, `-e` takes any number of values, so it keeps reading words until the next option. With `-e` before the name, it read `recall` as a second variable, and Claude stopped with "Invalid environment variable format: recall". With the name first, `-e` stops at `--`. This is also the order in the examples `claude mcp add --help` prints. Both paths are in single quotes, with each `'` written as `'\''`, so spaces, quotes, `$`, backticks, `;`, newlines and a leading `-` reach Claude as one argument each. The command uses the `recall` inside the running Recall.app as it is, so an app macOS runs from a temporary translocated copy would give a path that is gone after a restart. install.sh builds the app on this Mac, so it is not quarantined and is not translocated.

## 2026-12-10: Pause waits for one hand-over, not for the backlog

Pause asks the transcription workers to drop waiting chunks directly, so it no longer waits behind a stretch that is still finishing. It still waits for a chunk that the queue is in the middle of handing to a worker, which takes only as long as one `submit`. Without that wait the queue reported the chunk as dropped, pause deleted its clip, and the worker transcribed it anyway, then failed to save it. After the wait the worker decides: a chunk still in its queue is dropped and deleted, and a chunk it has already started is finished and kept, like any chunk that was being transcribed when pause came.

## 2026-12-10: Worker messages escape line breaks by code point

`recall worker` reads requests with Foundation's line reader, which also ends a line at U+0085, U+2028 and U+2029 (and at vertical tab and form feed, which `JSONEncoder` already escapes). `EmbeddingWorkerLine.encode` replaces those three with `\uXXXX` escapes. The replacement uses a literal search, because the default search compares whole characters: a line separator followed by an accent or a variation selector is one character, so it was left as it was and the request was still split in two.

# Terminal output

## 2026-11-30: `recall search` strips control and bidi characters

Window titles, URLs and screen text come from other apps, so a web page title can hold `ESC [ 2 J` or an OSC sequence that clears the terminal or renames its window. `TerminalText.clean` removes C0 and C1 controls, DEL and the bidi marks, embeddings, overrides and isolates before text output prints them. Tabs and line breaks become a space so words stay apart. Characters are removed rather than shown as `\u{1B}`, because the text is for reading and the visible leftovers (`[31m`) are harmless. JSON output is not cleaned: it is for scripts, which should get the text as captured, and the encoder escapes ESC. It does not escape C1 controls or bidi marks, so a script that prints JSON fields to a terminal should clean them itself.

# Screen capture

## 2026-12-10: Accessibility reads fail closed on timeout

Every question to another app now gives up after 0.25 s, set on the system-wide element so it covers windows and children too. A frozen app would otherwise stall each snapshot for seconds per element. A short timeout makes failed reads common, so a failed read must never count as "nothing there". If the window title cannot be read, the snapshot is dropped, because without the title we cannot tell a private window. If a node's role or subrole cannot be read, the walker treats it as a password field and skips it. A browser page whose address cannot be read is already skipped. The address bar stands in only when every read in the search for the page worked, including each list of children and each role, because it shows what the user is typing. Only `kAXErrorNoValue` and `kAXErrorAttributeUnsupported` mean the attribute is really empty. On a stopped test app every read came back as `kAXErrorCannotComplete` after 0.25 s, which counts as failed.

## 2026-12-10: The text cap drops a number left at the end

When a walk reaches the 50,000-character cap, `TextWalker` cuts the last line at a space instead of mid-word, and then drops whole words made only of digits, dots and dashes from the end of the text, across lines. A card number cut in half leaves too few digits for the card rule to catch, and the rest of it sits past the cap where the redactor never sees it. Dropping the numbers stores nothing instead of half a card. Words with a letter in them stay, so a key that ends in digits and a private key's `-----END ... KEY-----` line stay whole for their own rules.

The cost: text that ends in a number right at the cap loses that number, even when it was not a card. The drop has no limit, because any limit could stop in the middle of a card. So a window whose last part is all numbers, such as a spreadsheet column, loses everything back to the last word with a letter in it. The partial word at the cut is lost too, so a single line longer than the room with no space in it is not stored at all.

Two follow-ups close the gaps the plain cut also had. A card glued to a label, as in `Card:4111-1111-1111-` with the last group on the next line, now loses its digits too: a run of digits, dots and dashes at the end of the last word is dropped when a symbol such as `:`, `#` or `(` comes right before it. A letter, `_`, `+`, `/`, `=`, `~` or `@` before the run keeps it, so keys, tokens and URL hosts such as `user:pass@10.0.0.1` stay whole. And when the cap cuts a private key's END line short or leaves it out, the base64 key body above it is dropped, starting at the first line of 40 or more base64 characters, so short one-word lines above the key stay. Both cost a little text in the safe direction: `version:1.5.2` at the cap becomes `version:`, and a cut `-----END CERTIFICATE` or a run of 40-character hashes at the cap goes entirely.

A card after `=` or `/`, as in `Card=4111-1111-1111-`, is handled differently, because tokens use those characters and some also use dots and dashes. Cutting off only the run could leave a token start too short for its rule, as in `Bearer abcdef/1234-5678-90`. So when the run after `=` or `/` joins digit groups with a dot or dash and holds at least 10 digits, the whole word is dropped, label included: `Card=` is not kept. A short line right above a cut END line is taken to be the key's last line and goes too, and an indented END line, as in YAML, counts as well. The cost is a short word right above a cut line that starts with `-----END`, such as `Sent` above `-----END OF REPORT`, which goes with it. Key lines and the END line may also sit behind `> ` quote or `- ` list markers. A cut right after a quote marker leaves a bare `>` row, which an ordinary quoted line cut there leaves too, so it counts as a left-out END line: the long key lines above it go, but a short line such as `> thanks` stays.

Not covered: a card glued straight to letters (`card4111-...`) is not told apart from a token's tail. If the cap leaves out the whole END line, a short last line alone is still stored, because it cannot be told apart from a word like `Inbox`.

## 2026-12-10: Exclusion hosts compare in Punycode

Browsers report `bücher.de` as `xn--bcher-kva.de`, but people type the name the address bar shows. `ExclusionList` now writes every non-ASCII label in Punycode on both sides before comparing. Foundation has no public IDNA call on macOS 14, and whether `URL` encodes a Unicode host differs between macOS versions, so we use a short RFC 3492 encoder instead of a new dependency. It lowercases and composes accents first, but it does not apply the full IDNA mapping table, so rare names that IDNA would rewrite may still not match. It does read the ideographic and fullwidth full stops as dots, since Japanese and Chinese keyboards type them, and it decodes a percent-encoded host, which is what `URL` makes of a Unicode name taken from the address bar.

## 2026-12-10: A growing line merges only where it sits

When a window's text grows, such as a chat reply streaming in, `MomentMerge` updates the last moment instead of saving a copy. If exactly one old line is gone, it counts as grown only when the line at the same position on screen starts with it and is new. Before, any new line that started with it counted, so `Hi` followed later by a new `History of Greece` line overwrote the moment and `Hi` could no longer be found. The cost: when a line appears above a line that is growing in the same capture, such as a status row over a chat reply, Recall saves a near-copy instead of merging. An extra row loses nothing, while a wrong merge loses text.

# Redaction

## 2026-12-10: A card next to another number widens the mask

`CardNumberFinder` took the first stretch of groups that passed as a card. A phone number right before a card, `415-555-0005` then `5555 5555 5555 4444`, joined the card's first two groups into 18 digits that pass Luhn, so the card's last 8 digits stayed visible. Now the finder widens a stretch to any card that starts inside it and reaches further. The cost: the number next to the card is masked too. The widening repeats, so a run of numbers that keep forming cards with each other can be masked as one, as in a long column of 4-digit cells or a list of phone numbers one per line. Skipping the earlier start instead would keep the phone number, but then a security code after a card could pass Luhn with the card's later groups and leave its first group visible.

## 2026-12-10: A card across a line break needs card-sized groups

A list of US phone numbers one per line lost about half its lines to card masks. One line's last group joined the next line's `415-555`, as in `0107\n415-555`, and about one such join in ten passes Luhn and starts like a card. Now a stretch that crosses a line break may hold a group shorter than 4 digits only as its last group, or as its first group when that group is alone at the end of its line. Cards print in groups of 4, or 4-6-5 for Amex and 4-6-4 for Diners, with at most a short last group as in 4-4-4-4-3, so checkout boxes and a card wrapped onto the next line still match. The short first group keeps a card written without spaces and hard-wrapped after its first 3 digits, `424\n2424242424242`, masked. A phone line never ends in a short group, so this does not bring phone lists back. A phone number before a card on the line above now mostly stays visible: only its last 4 digits can still join the card, as in `415-555-3008` above `5555 5555 5555 4444`, and then those 4 digits are masked with it. On one line nothing changes. Lines of bare 4-digit numbers, such as a spreadsheet column, can still form a false card.

## 2026-12-10: `get_digest` builds a recap by rules until a written digest exists

Until today, `get_digest` and `GET /v1/digest` returned 404 because nothing writes `digests/<date>.md` yet. The model-written digest (#7) needs a model on the Mac, so an assistant asking "what did I do on Tuesday" got nothing back. Now, when the file is missing, `DayRecap` builds a short Markdown recap of that local day from what Recall already stores:
- the apps, with the first and last time each was seen and how many windows it had;
- the twelve windows with the longest span from first to last seen;
- up to fifteen web searches.

It leaves out screen text, so it stays at about 2 KB and passes on nothing the window titles and search words don't already show. A written digest file still wins whenever one exists, so the model digest can take over without changing the tool. Two trade-offs. A window's span runs from when it was first seen to when it was last seen, so a window opened in the morning and glanced at again in the evening looks long. And `windowVisits` keeps only the 500 most recently seen windows of a day, so on a very busy day the earliest windows can drop out. Both are fine for a recap and cost no extra storage.

Each title, app name, address host and search is cut to 80 code points rather than 80 characters, because a page title of one letter carrying thousands of accents is a single character and would make the recap megabytes long. Control characters become spaces and text direction controls are dropped, so a title can neither break the Markdown nor show the model text in a different order from what it holds. Apps with the same time are listed by name, so the same day always gives the same recap.

## 2026-12-10: A quoted or listed key line needs 40 base64 characters

When a key's BEGIN line has scrolled off, `privateKeyTail` also masks body lines that start with a `> ` quote or a list marker (`- `, `* `, `+ ` or a number like `1. `). A marked line counts as key body only when it has at least 40 base64 characters, the same length the text cap uses to find a key's first line. Without the limit, a list like `- Inbox`, `- Sent`, `- Archive` or reply lines like `> cheers` right above a key were masked with it, up to 400 lines, even above a key with no markers that main already handled. Key lines are 64 to 76 characters, so real keys still match. The key's last line and a PGP `=Ab3d` checksum line may be short. Lines with no marker keep the old rule, so a one-word line like `Thanks` right above a key is still masked. The cost: a marked line of 40 or more base64 characters, such as `- ` and a full commit hash, right above a key is masked too.

## 2026-12-10: Excluding a browser also excludes its web apps

Chrome, Edge and other Chromium browsers give each installed web app the bundle ID `<browser ID>.app.<app ID>`, and `BrowserURLReader.isBrowser` already treats those as the browser. `ExclusionList` matched bundle IDs exactly, so a user who excluded `com.google.Chrome` still had its web apps captured. Safari's Add to Dock apps do the same with `com.apple.Safari.WebApp.<app ID>`. An excluded ID now also matches IDs that start with it plus `.app.` or `.WebApp.`. Only those count, so helpers such as `com.google.Chrome.helper` are not affected.

## 2026-12-10: A card's last group may be 1 or 2 digits

A 17 or 18 digit card printed as `4-4-4-4-1` or `4-4-4-4-2` was never masked. The regex needed every group to have at least 3 digits, so the run stopped before the short last group, and the first 16 digits alone usually fail Luhn. Now the last group of a run may have 1 or 2 digits when it sits at most 3 characters after the group before it. Only the last group, so runs of small numbers such as `1 2 3` do not join up, and only after a narrow gap, so a padded card followed far off by a month or a count, as in `4242      4242      4242      4242      12/28`, still has its run end at the card and stays masked. A padded card followed closely by a short number, as in `4242      4242      4242      4242 12/28`, takes the short group into its run, so a padded card does not need to reach a 1 or 2 digit last group to count as using the whole run. The cost: a 1 or 2 digit number right after a valid card, as in `4111 1111 1111 1111 2`, is masked with it when the longer stretch also passes Luhn, about one time in ten. For the same reason a 16 digit number that is not a card, such as `Order #5793 2326 6689 2347 63`, is masked about one time in ten when a short number follows it. Masking a stray digit is the safer mistake.

## 2026-12-10: MCP answers drop hidden characters

Window titles, page text and transcripts come from other people's apps and pages, and they can carry characters a person never sees but a model still reads: Unicode tag characters (U+E0000 to U+E007F, which can spell out a whole hidden instruction), direction overrides such as U+202E, and zero-width spaces. `MCPTools.result` removes them from every tool answer after JSON encoding. They are never JSON syntax, so taking them out can't break the encoding. C1 controls (U+0080 to U+009F) go too, because the JSON encoder escapes only C0 controls. So do the supplementary variation selectors (U+E0100 to U+E01EF), the invisible operators U+2061 to U+2064, the soft hyphen, U+034F, U+180E and the Hangul filler U+3164. The zero-width joiner and U+FE0E and U+FE0F stay, because emoji need them. One known loss: the England, Scotland and Wales flags are built from tag characters, so they show as a plain black flag. Only what an assistant reads is cleaned; the stored record and REST answers stay unchanged.

## 2026-12-11: A stop from the capture source waits its turn on `lastChange`

`FrameRecorder` runs each start or stop of capture as a task chained on `lastChange`, so one change finishes before the next begins. When the source stopped by itself, for example because the displays changed, `sourceStopped` stopped capture straight away instead of joining that chain. The actor lets other calls run while it waits for the source to stop, so a resume or state change arriving then saw capture already off and started it again. The old stop then finished on top of the new start: it finished the new frame inbox and the source dropped the new frame handler, leaving capture marked on with no frames until the next pause and resume. Now the stop and the restart it schedules are queued on `lastChange` like every other change, and the check that the stop belongs to the current capture runs only once the changes before it are done. A start that arrives during the stop waits for it and then starts cleanly. The restart timer still goes through `followState`, so it too runs after anything pending.

## 2026-12-11: A held frame is dropped if the front window changed before release

Frames wait 2 to 4 seconds in the hold before they are saved, and the front window check used to run only at release. A frame of a bank page that arrived just before the user switched to an allowed window was judged by the allowed window and saved. Now each allowed frame records the front window's ID and title when it arrives, and at release `FrontWindowJudge.block` drops it with `frontWindowChanged` if the front window is no longer the same. Having no front window counts as a window of its own, so a frame is also dropped when the window was hidden or closed before release, or when one appeared where there was none. No window at both ends still passes. This fails closed: switching windows or a title change during the hold drops the frames from that moment, which loses a few seconds of capture around each switch. The cost is one extra window list call per arriving frame, which the gate already makes for its own verdict.

## 2026-12-10: The first launch stays paused until "Start recording"

The welcome window's buttons promise that recording starts when the user clicks "Start recording". Before this change, capture started as soon as the app launched, while the window was still open, and "Skip for now" didn't pause anything (review of PR 32, item 13). Now, on a first launch (no `onboarding.json` yet), the window writes `paused = true` to `control.json` before the sources start. "Start recording" clears it as before. Skipping or closing the window leaves Recall paused, and the menu shows Resume recording. Later launches that bring the window back for a missing permission don't pause, because that user already chose to record.

## 2026-12-11: A device change during start is handled once start finishes

AVAudioEngine can post a configuration change from inside `engine.start()`, most likely on wake while a Bluetooth headset reconnects. `StreamRecorder` hears about it through `inputStopped`, which can run while `tryStart` is still waiting on `input.start`, and back then it saw `running` still false and dropped the change. `MicrophoneInput` had already removed its observer, so nothing would report the dead engine again, and the status said "recording" while the mic heard nothing. Now `inputStopped` remembers the reason when the current session is not running yet, and `tryStart` hands it back to `inputStopped` in a new task once the session is running, so the input is stopped, the open chunk saved and a retry scheduled the same way as for a change that comes later. The new task runs after `tryStart` returns, so `busy` is already clear and `stopInput` is not skipped. Everything stays on the actor, so no new lock is needed. The remembered reason is cleared at the start of every `tryStart`, and the session check keeps a stop from an older session from leaking into a new one. Setting `running` before `input.start` was the other option, but then a failed start and a stop during start would both need undoing, which is more code to get wrong.

## 2026-12-11: Meaning search reads vectors in pages

Meaning search used to read every stored vector, and do the distance math for each one, inside one `database.locked` call. Every recorder writes through that same lock, so a search over a few months of vectors could hold up screen text, audio and video saves for seconds. Now `forEachMomentVector` and `forEachTranscriptVector` read 512 rows at a time, ordered by the embedding table's rowid, and let go of the lock between pages. The caller's math runs outside the lock. A second read-only connection would also work, but it means a second key unlock and more code for the same gain. The cost: a search no longer sees one fixed snapshot, so a vector saved or deleted while a search runs may or may not be counted. For a search that is fine. `counts()`, which runs after each indexing round, still counts the embedding rows under the lock. It reads no vectors and does no math, so it is much shorter, and it is left for its own change.

## 2026-12-10: Sound without words gets one retry, then is marked done

The 2026-11 entry on empty text for loud audio left such clips pending so that a later pass could try again. Nothing ever stopped those retries. Music or noise that the engine can't turn into words stayed pending for the whole retention period, was transcribed again on every launch, and grew the catch-up backlog that pause has to wait behind (review of PR 32, item 3). A live chunk with sound but no text still stays pending, so the catch-up on the next launch, or `recall transcribe --pending`, gets one more try. A chunk deferred because the queue was full never had its live try, so its first catch-up in the same run leaves it pending too. If the catch-up also gets no text, it saves the empty row that already marks silence as done. That limits each clip to two tries. Real speech that the engine missed twice is lost, which is a fair price for a bounded backlog.

## 2026-12-11: `/v1/frame` keeps the last decrypted video segment

Each `/v1/frame` request used to decrypt the whole 5-minute video segment to a plaintext file in the playback folder, take one picture from it and delete it. Stepping through frames on the search page sends several requests at once for the same segment, so the server decrypted it again and again and held several plaintext copies of it on disk at the same time. Now `RecallQueries` owns one `DecryptedSegmentCache`, an actor that keeps only the most recently decrypted segment. Requests for a frame in that segment reuse its plaintext file, and requests that arrive while it is still being decrypted wait for the same decrypt. When a frame from another segment is asked for, the old plaintext file is deleted as soon as the last request still reading it is done, so only the latest segment's plaintext is kept, plus older ones only while a request is still reading them. Going back to a segment that a request is still reading reuses its file instead of decrypting it a second time. A failed read drops the entry, so a broken file is not cached. Stopping the app's server, "Delete last N minutes" and the retention job clear the cache and delete the file before they finish, so deleted video does not stay decrypted. `recall server run` and `recall ui --serve` stop on Control-C without clearing, and a killed process can't clear either; the media sweep deletes playback files older than 15 minutes when Recall.app starts or retention runs, which covers those cases. The CLI and other `FrameReader` users pass no cache and keep the old decrypt-and-delete behaviour. The plaintext is also deleted once no request has read it for 30 seconds, so it does not stay on disk while nobody is looking at frames. The cost is that the last segment a person looked at stays decrypted in the private playback folder for up to 30 seconds after they stop, and coming back after that decrypts it again.

## 2026-12-11: A pause during a display-change stop still throws the open segment away

The stop after a display change keeps the open segment, and it now waits in the same queue as pause and resume. So a pause that arrived while the source was stopping ran only after the segment was saved, which broke the rule that pause throws the open segment away. `stopCapture` now keeps open segments only when recording is not paused at the moment the source has stopped and its frames have drained.

## 2026-12-11: Words for a clip replace its empty done row

A clip with sound but no words gets an empty transcript row so it is not tried again on every launch, and a second save of a clip that already has a transcript is skipped. Together they could lose words: if `recall transcribe --pending` wrote the empty row first and the app then heard real words in the same clip, the words were dropped for good. Now a save that has any text first deletes the clip's empty rows in the same time range, inside the same transaction, and then saves. A save with no words still never replaces anything, so an empty row can't undo a real transcript.

## 2026-12-11: Control-C on a terminal server deletes the decrypted video first

The search page's frame viewer keeps the last decrypted video segment for up to 30 seconds. `recall server run` and `recall ui --serve` stop on Control-C, and they used to exit at once without stopping the server, so that plaintext stayed in the playback folder until the media sweep found it at least 15 minutes later. Both now catch SIGINT and SIGTERM, stop the server, wait for the cache to delete its files, and then exit with the usual 128 plus the signal number. The usual clear leaves a file that a frame request is still reading, because that request deletes it when it finishes, but the process is about to exit, so these commands delete every decrypted file, including those still being read. A SIGKILL or a crash still leaves the file for the sweep.

## 2026-12-11: A pause during a device-change stop wins

When the mic reports a device change, the recorder stops the input and schedules a retry. Stopping the input can take a moment, and a pause that arrived during it set the status to off, but the device-change path then set it back to "waiting to retry" and scheduled a restart. The mic stayed off, but the status said it was waiting to retry while paused. After the input has stopped, the device-change path now returns if recording is no longer wanted.

## 2026-12-11: Onboarding points at the menu, not Terminal

The privacy box in onboarding told people to run `recall pause` and `recall delete --last 15m --yes` in Terminal. The people onboarding is for may never open Terminal, and the menu already has Pause recording and Delete last 15 minutes, so the box now names those. Deleting everything still points at the uninstall script, because there is no menu item for it. The microphone step said it records "in calls", but the mic records whenever Recall is not paused, so it now says that.

## 2026-12-11: The welcome window offers "Connect to Claude"

New users only found the Claude setup in the menu. The welcome window now has a short "Connect to Claude (optional)" row under the permission rows, with one sentence on what it does and a button. The button calls the same `showClaudeSetup` as the menu item, through an `onConnectClaude` closure that `AppDelegate` sets on `OnboardingWindow`, so the command and the alert that shows it live in one place. The result is shown the same way as from the menu: the alert with the command and its Copy button. The row has no done state and doesn't count as a missing step, so it never holds up "Start recording" or "Skip for now". This is view wiring only, so there is no new model logic and no new unit test.

## 2026-12-11: A menu switch turns the local server on and off

The search page and the HTTP route for Claude need the local server, and the only way to turn it on was to add `"server": {"enabled": true}` to `config.json` by hand and restart the app. Now the Recall menu has a checkmark, "Local server (search page)". Choosing it writes `server.enabled` to `config.json` through `ConfigFile.setServerEnabled`, so the choice survives a restart, and then starts or stops the `LocalServer` that is already in the running sources. There is no restart, because the server's settings and HTTP listener are made at launch whether or not it is on; only `isEnabled` had to become actor state, set by `setEnabled`. Once the sources exist, the switch waits in the same lifecycle queue as start and stop. Before that, while launch is still opening the database, the switch can only write `config.json` and the menu, and launch has already read the old `config.json`, so after the database opens launch copies the menu's value into the server settings before it builds the server. Otherwise turning the switch off during that wait left the server listening while the menu and `config.json` said off. The writer first loads the file with the same checks as launch and refuses to touch a file that doesn't load, so a broken config is never overwritten. It rewrites the JSON with sorted keys, which keeps every setting but can change the order and spacing of a hand-edited file; a text patch that keeps the layout would be more code for little gain. The switch lives in `config.json`, not `control.json`, because `control.json` is what the REST API can change, and the API must not be able to turn the server that serves it off and on. If the server failed to start at launch, for example because the port was in use, the status line keeps saying so until the next launch even after the switch starts it; clearing that needs a change to how `LiveSources` keeps start failures, which is left for its own change.

## 2026-12-11: A pause during a device-change stop throws the open audio away

A pause throws away the audio chunk being recorded. When the mic reported a device change, the recorder was already stopping the input and keeping that chunk, so the pause's own stop returned early and the chunk was saved and sent for transcription anyway. The recorder now remembers that the last turn-off asked to throw the chunk away, and the stop that is already running checks that after the input has stopped and discards the chunk instead of saving it. A later turn-off that keeps the chunk, such as a lock right after pausing and resuming, does not undo that; the mark is cleared only when the next start begins recording. Clearing it there, not when the start is asked for, keeps the audio after a pause and resume that both land during a slow start. Quitting and locking the screen still keep the chunk, as before. This is the audio twin of the screen fix of the same day.

## 2026-12-11: The server switch turns itself back off when the server can't start

If the menu switch could not start the local server, for example because another program used the port, the menu stayed ticked and `config.json` said the server was on while nothing listened. The next launch then tried again and failed the same way. Now a failed start stops the server, writes `false` back to `config.json`, unticks the menu and shows the error, so the switch always says what is running.

## 2026-12-11: App and speaker together search each side with its own filter

`app` only applies to screen text and `speaker` only to audio. A search of all kinds with just one of them leaves the other kind out, because the person asked about that app or that speaker. With both set, the old rule left both kinds out, so the search page, `/v1/search` and `recall search` returned nothing and gave no reason. Now screen text is searched by the app and audio by the speaker, and the two lists are merged like any search of all kinds. A filter for the other kind, such as a speaker on a screen-only search, is ignored instead of emptying the results; the search page already blanks it.

## 2026-12-11: Screen text older than 10 minutes is not linked to a frame

`MomentStore.rowID(atOrBefore:)` gave the newest moment that started before a time, however old, so `/v1/context` and the frame links made when a video segment is saved could show text from hours before as the screen text of a frame, for example after screen text stopped being read while video kept recording. It now still takes only the newest moment that started before the time, but returns nothing when that moment's last update, `coalesce(updated_at, timestamp)`, is more than `MomentStore.onScreenLimit`, 10 minutes, before the time. A moment's start alone would be the wrong test, because a window whose text keeps growing keeps one row from its start and only moves `updated_at`. Capture reads screen text every 2 seconds by default and moves `updated_at` on each change it merges, and a merge needs the last save under 60 seconds before, so a window that is changing is never more than about a minute behind. Text that does not change at all is not written again, so a screen left exactly the same for more than 10 minutes, such as a page read without scrolling, now has no text linked to its later frames, where the 2026-11-29 rule linked it. We accept that: the frame itself still shows the screen, and no text is a safer mistake than old text labelled as what was on screen. Refreshing `updated_at` while text stays the same would avoid it, but would add a write every tick and keep the embedding indexer, which waits for a moment to settle, from ever indexing that moment. Ten minutes is ten times the merge gap, long enough for most reading with an occasional scroll, and short enough that an answer is not from a different task. The newest moment is picked first and then tested, so a query where it is too old stops at one row instead of scanning every older moment.

## 2026-12-11: Empty transcript rows stay out of the timeline, transcript list and context

An empty transcript row only marks audio as done. `segments(withTextOnly: true)` drops these
rows in SQL, so the server's timeline, transcript list and context (and the MCP tools built on
them) never show them or spend their limit on them. The audio code still sees them.

## 2026-12-11: The idle meaning indexer only looks at rows it has not seen

Every 30 seconds while it had nothing to do, `EmbeddingIndexer` asked for rows without a vector, and that query walked the whole history under the database lock to find out that the answer was empty (issue #76). The indexer now keeps a watermark in memory: the highest moment rowid and transcript id below which every row has a vector or a failure mark. Each pass first moves the watermark up to just below the oldest row that is still waiting, which reads only the rows above it, and then asks for pending rows above it only. Above the watermark the query reads the rows by rowid range and sorts the few it finds, with `NOT INDEXED` so SQLite does not walk the time index over the whole table instead. With no watermark, after a launch or a model change, the old full query runs unchanged, so a large backlog is still read newest first with an early stop.

New rows always get a rowid above the old maximum, but some changes make a row below the watermark need a vector again: a moment or transcript whose text or speaker changes after it was embedded, `clearFailures`, a model switch, and a deleted row whose rowid a new row takes again. A cheap check in Swift cannot see these, because a moment keeps its creation time when it grows, transcripts have no change time at all, and the CLI writes from another process. So schema version 5 adds a one-row table, `embedding_queue`, and triggers that raise its number whenever a vector or failure mark is deleted, a moment or transcript is deleted, or a transcript's text changes. The existing triggers already delete a row's vectors when its text or speaker changes, so a grown moment that was already embedded raises the number through them. A moment that grows before it was ever embedded does not raise it, which matters because that happens every few seconds while someone types; such a row is still waiting, so it is above the watermark anyway. When the number differs from the one the watermark was made with, the indexer starts again from zero for one pass. The indexer's own saves delete nothing in the usual case, so they do not reset it.

The watermark is not stored, so every launch reads the history once. That is one scan per launch instead of one every 30 seconds, and it keeps the stored state to a single counter that cannot drift from the rows. A row written with a time in the future stays waiting until that time passes, and the watermark stays below it until then, so the check grows with the rows written since; that is the same as before for those rows and no worse. Deleting many rows raises the number once per row, which costs a small update per row on top of the FTS triggers that already run.

## 2026-12-12: get_current_context is the MCP tool Claude calls first

`get_current_context` answers with a plain-text note, not JSON, of the apps, windows, pages and web searches of the last 30 minutes, newest first. It reads the same rows as `get_recent_activity` and `get_web_searches` (`windowVisits` and `searches`), merges them into one list by time and cleans each name with `DayRecap.oneLine`, so no screen text and no line breaks from a title reach Claude. The note is capped at 1,024 bytes of UTF-8 so that calling it first costs little context: whole lines are dropped from the oldest end until it fits, so a character is never cut in half. The header always stays and is ASCII and short. The formatter, `RecallQueries.currentContext(minutes:visits:searches:timeZone:)`, is a pure function of the rows so it is tested without a database and a later `recall context` command can reuse it. The tool takes no arguments: 30 minutes is what "what am I doing now" means, and `get_recent_activity` already covers longer ranges. The server instructions now say to call it first, and `get_recent_activity` no longer does.

## 2026-12-12: `recall transcribe --pending` reads config.json

Catching up on waiting audio from a terminal now uses `transcriptionTier` and
`audio.multilingual` from `config.json`, so its transcripts match what the app would write.
`--tier` and `--multilingual` / `--no-multilingual` still win when given. A single file without
`--pending` keeps the flag defaults, since it is not the app's recorded audio.

## 2026-12-12: The day recap ranks windows by estimated dwell time

The recap ranked apps and windows by last seen minus first seen, so a tab seen at 9:00 and again at 17:00 counted as 8 hours even with other work in between. `DwellEstimator` in RecallKit now gives each moment its own estimate: `updated_at - timestamp` (how long the same screen stayed and kept growing), plus the gap from its last update to the start of the next moment, capped at 300 seconds. The gap starts at the last update rather than the start, so the time the moment was being updated is not counted twice, and a next moment that starts before the last update adds no gap. The last moment has no next moment, so it gets only its updated span, which is zero when `updated_at` is not set; guessing a tail there would credit whatever was on screen before the Mac slept or recording stopped. Input in any order is accepted: moments are sorted by start time inside, and the answer comes back in input order. RecallServer depends on RecallKit, so the estimator lives in RecallKit, where later RecallKit features can use it too.

`DayRecap` adds up the estimates for each app, window title and URL, the same key `windowVisits` groups by, and ranks apps and windows by that sum. The window list still shows first to last seen as its span, so its heading now says "most time on screen". The recap reads every moment of the day for this, without a limit, because a limit would cut the day short and change the ranking; moments are merged per window as text grows, so a day is a few thousand rows. A moment that started the day before still counts its whole estimate.

## 2026-12-12: The app build and `recall server run` work with Swift 6.4

Two things on main broke on a Mac with Xcode 27.2 and Swift 6.4.2. CI uses an older Swift, so it stayed green.

### The search page is accepted in either bundle layout

The newer build system writes `Recall_RecallServer.bundle` as a full bundle, with the page at `Contents/Resources/SearchPage`. The older one puts `SearchPage` at the top of the bundle. `scripts/build-app.sh` only looked at the top and stopped with "the search page bundle is missing". It now asks `scripts/search-page-dir.sh`, which accepts either place and fails only when neither has an `index.html`. The app and the CLI already looked in both places at run time; a test now covers both for each, and for the script.

### `recall server run` no longer calls `dispatchMain`

The command parked itself with `dispatchMain()`, which must be called on the main thread. With Swift 6.4 the command no longer runs there, so the server crashed at start. It now starts the server and then sleeps in a loop. Control-C and a terminate signal still stop the server and delete the decrypted frames, as before.

Checked on the built app with a throwaway data folder: `recall server run` listened, `/ui/` returned the page from `Contents/Resources/SearchPage`, a file that does not exist returned 404, and Control-C stopped it with no crash report.

## 2026-12-12: How `SessionSplitter` reads the work sessions rules

`SessionSplitter.split` turns a day's moments into work sessions (rank 3 in the feature ideas). It is a pure function with no storage, server or UI use yet. Where the rule was open to more than one reading, it takes the simplest one:

- A moment lasts from `timestamp` to `updatedAt` (or just `timestamp`). The gap that splits is from the latest end so far to the next moment's start, and it must be over 10 minutes.
- A moment's bag holds its app name, its URL host and its title tokens, each counted once per moment. IDF treats each moment of the input as one document and is `ln(1 + N / df)`, so a feature seen in every moment still weighs `ln 2` instead of 0 and a day with one moment still has bags that are not empty.
- A window's bag is the sum of its moments' bags, by count, not by time on screen. Every minute from the first moment, the 5 minutes before are compared with the 5 minutes after. A step where either side is empty has no score and never splits. Consecutive steps under 0.15 count as one switch, cut at the lowest one, before the first moment at or after that step, so a cut is placed to the nearest minute.
- Short pieces (under 3 minutes, from first start to last end) are handled shortest first. A piece with neighbours on both sides whose bags have cosine 0.5 or more is a detour, and all three become one session. Any other short piece joins the neighbour more like it, the earlier one on a tie. A piece never merges across a gap over 10 minutes, so a short burst between two idle gaps stays its own session. Doing both rules in one loop, shortest first, keeps a one-moment shard left by a cut from hiding a real detour.
- A session's name is its top 3 title tokens by summed IDF weight over its moments, ties in alphabetical order. A session with no title tokens takes its first moment's app name.
- Tokens are lowercased runs of letters and digits, at least 3 characters, minus a short stop list.

## 2026-12-05: Addendum to "Sleep and lock hardening after review", the lock check and the audio away check

A second review of PR 91 asked for two more changes.

### The lock check learns the key on this Mac

On this Mac, with the screen unlocked, the session dictionary is there, the user is on the console, and `CGSSessionScreenIsLocked` is absent rather than false. Under the earlier rule that meant the probe never cleared a lock, so a missed unlock notice left Recall stopped until the next lock and unlock. Treating "absent" as unlocked everywhere would fix that and also unlock the day Apple renames the key. Neither is good enough, so the probe now calibrates itself.

- "Dictionary present, on console, key absent" counts as unlocked only after Recall has seen the key present and true while a lock notice said locked, on the macOS build it is running now. The check happens when the lock notice arrives and again at each 5-second probe while that lock holds, so a key that turns true a moment after the notice still counts.
- The confirmation is stored in `lock-check.json` in the data folder with the build number (`kern.osversion`) and the time. A different build number throws it away at launch.
- A lock notice that arrives while the probe does not read locked throws it away too. If the key then turns true while the same lock holds, the next probe confirms it again. While no confirmation is held, only an unlock notice clears a lock, as before.
- `recall status` shows the mode: "Lock check: confirmed on this macOS build (build)" or "Lock check: notices only".
- The store and the build number source sit behind `LockCheckStore` and `SystemBuildSource`, so tests fake both.

I traced the plain wake with no lock at all, the common case of a Mac that asks for no password on wake. At wake the coordinator reads the probe once. With the key absent it reads neither locked nor another user, so `lockWins` adds nothing to the gate, and the sources start at once, before and after calibration. Nothing was broken there, and two tests now hold it. A lock exists only if a lock notice arrived or a probe read locked. A wake after a lock notice stays stopped.

### The audio recorder has its own away check

Before, a source whose stop hung kept doing what it was doing. Frames and screen text ticks read the gate directly, but audio had no such check, so a microphone whose stop hung could keep saving clips through a lock.

- Each stream recorder now checks the gate's audio check (`AwayGate.audioCheck`, true for lock, screensaver, another user and dark wake, false for display sleep alone) in the callback where an input hands it samples, before they reach the chunker. A sample that arrives while away is dropped there. Nothing from it is saved or sent to transcription, however long the stop takes. The check runs at arrival, not when the drain gets to the sample, because a sample queued during the lock could otherwise be processed after unlock and saved.
- System audio released from the privacy hold after the lock goes through the same callback and is dropped. A normal stop of the system input also drops the hold, as before.
- The microphone is released on lock the same way as before: the lock reaches the recorder, which stops the input, removes the tap and stops the `AVAudioEngine`. If that stop hangs, the drop above still holds.
- Display sleep alone still keeps audio, as decided in the earlier addendum.

Still open: the hold check needs the sample to arrive during the lock. System audio captured during a lock and still held when the session comes back would be released if the lock never reached the recorder at all, because `SystemAudioInput` stops holding only when its own stop runs. That needs a lock that never reaches the recorder, because the recorder's own earlier stop is still running or a source before it hangs, and a lock shorter than the 10-second hold. A real run should confirm the key behaviour on a real lock and unlock, and that `lock-check.json` appears after the first lock.

## 2026-12-12: A busy port is retried at start and after wake, but the menu switch fails at once

Main and the sleep work each changed what the local server does when its port is taken, and the merge keeps both.

When Recall starts the server itself, at launch or after wake, a taken port is not an error. The server keeps trying, waiting 2 s, then 4 s, up to 60 s, and `recall status` says when the next try is. After wake another program often holds the port for a moment, so giving up there would leave the server off until the next launch.

When you turn the server on from the menu, it tries once. If the port is taken the call fails, the status line says "could not start", and the menu turns the switch back off, as it did on main. A switch that looked on while the server kept retrying in the background would be the misleading state that change removed.

`start()` therefore no longer throws for a taken port; only `setEnabled(true)` does. Main's test that expected `start()` to throw now checks the retry instead, and a new test covers the menu path.

## 2026-12-12: Review fixes for PR #91: a pause always holds, one retry loop, away frames counted

### A pause reaches a source whose stop is still running

When a source's stop ran past 10 seconds, `LiveSources` set it aside and later pauses skipped it. A microphone stuck in its stop could keep saving 30-second clips after the user paused. Now a pause, or any other state change, is also sent to a set-aside source, without waiting for it. In the audio recorder a pause marks the open audio for discard, and the saving loop drops every sample that arrives while that mark is set, so nothing more is saved even while the stop is still stuck. A test hangs the stop, pauses, plays 40 seconds of tone and finds no clip and no transcript job.

### The server keeps one retry loop, and off means off

`LocalServer` scheduled a retry after any failed bind, even when the server had been switched off or started again meanwhile. The status could say "trying again" for ever after the switch went off, and two retry loops could run. A failed bind now sets the status and schedules a retry only if the server is still wanted and that attempt is still the current one, and it cancels the old retry before storing a new one. Tests cover both orders: off during a bind, and a second start during an older bind.

### Frames dropped while away show in status

Frames that arrive while the screen is locked or asleep were dropped without being counted in the frame ledger, so status showed frames received with no outcome. They are now counted as "screen locked or asleep".

## 2026-12-12: Forget recent can delete the last day

The menu gains "Delete last day…" after the 5, 15 and 60-minute items, and `recall delete --last` accepts days (`1d`). `24h` already worked; `d` is added for whole days, positive whole numbers only, under the same one-week cap, so `8d` is refused. The day item uses the same `deleteLast(minutes:)` path and confirmation as the others. `RecentDuration.phrase(minutes:)` names the span, so the menu, the confirmation and the CLI say "the last day" instead of "the last 1440 minutes"; minute counts that are not whole days read as before.

## 2026-12-12: Search drops near-duplicate screen results

A search often found the same window many times: each capture of a page that changed a little is its own moment, so 20 results could be 20 copies of one tab. `Diversify.apply` now runs over the fused, ranked list before the limit is taken, in rank order.

- A screen result whose text is within Hamming distance 3 of an already kept screen result's SimHash is dropped, whatever window it came from. This catches the same text seen in two places, such as a build error shown in Xcode and in Terminal.
- `SimHash` is 64 bits over the lowercased words of the moment's full text (split on anything that is not a letter or digit). Each word is hashed with FNV-1a and then mixed with the MurmurHash3 finalizer, because plain FNV-1a of short words that differ in one character, such as "1" and "3", shares many bits. Swift's `Hasher` is not used because it is seeded per process. Text with no words gets no SimHash and is never treated as a duplicate.
- The threshold 3 is conservative: a one-word change in a 27-word text gives about 2 to 5, unrelated texts about 30. Only text that is almost the same is dropped. Short texts that share most words, such as "report number 1" and "report number 3", stay well apart (7 or more).
- The full text is hashed, not the snippet, because a snippet depends on which search found the item and where the match was.
- Audio results are not compared. Speech rarely repeats word for word, and two speakers saying the same thing are worth seeing.
- Each kept result counts the near duplicates it absorbed in `SearchItem.similar`. Nothing shows the count yet; a later change can show "+N similar".

The candidate lists were already 3 times the limit, so the user still gets up to `limit` results when some are dropped.

There is no cap on results per window. A window whose title never changes (Terminal's "zsh", a Slack channel, Mail's "Inbox") holds many unrelated texts, and a cap would hide them with no sign that anything was left out.

## 2026-12-12: The menu says what Recall saw today

"42,318 moments saved" grew forever and told a person nothing about whether Recall was useful today. The menu now says "Today: 6 apps, 14 web searches" instead: proof that it is working, in words that match what Claude can ask about. It counts distinct apps with a moment saved since midnight with one `count(DISTINCT app_name)` query over the timestamp index, and distinct web searches with the same rule `/v1/searches` uses, from at most 5,000 page addresses. Housekeeping reads it off the main thread at most once a minute, and the menu only redraws when the numbers change, so it costs two small queries a minute and writes nothing. Until the first read, the menu shows the moment count as before; a failed read keeps the last line, and losing the database clears it. No time-spent figure: Recall stores when a window was first and last seen, not how long it was in front, so any number of hours would be made up.

## 2026-12-12: A fingerprint cache for revisits, not yet wired into capture

`ChangeDetector` remembers one fingerprint, so switching A, then B, then back to A saves A a second time. `FingerprintCache` in `RecallScreen` holds the last 64 fingerprints, each mapped to the `UUID` of the moment row it was saved as. A look-up that hits moves that fingerprint to most recent, an insert past 64 drops the least recently used one, and inserting a fingerprint already held replaces its moment id and makes it most recent. At 64 entries a dictionary plus an array for order is simple enough.

It is not used by `CapturePipeline` yet. A hit should only move the existing row's `updated_at`, and the store has no call that does only that. `MomentStore.update` also writes `window_title`, `url` and `text`. Reusing it on a hit would be wrong in two ways. The row may have grown since the fingerprint was cached, because `MomentMerge` updates a row in place, so writing the revisit's text back would shrink it. And any change in text or title fires `moment_embeddings_after_text_change`, which deletes the row's vectors and makes the indexer embed it again. Every update also deletes and reinserts the row in `moments_fts`.

The next step is a store call that sets only `updated_at` for an id. That touches neither text nor title, so the embedding trigger does not fire. The `moments_fts` update trigger still runs, deletes and reinserts the same values, and search results do not change. With that in place, `CapturePipeline` checks the cache after `ChangeDetector` reports a change and before the merge check, and inserts into the cache only after a real `insert` or `update` has succeeded. Excluded apps and private windows return before that point, so they are never cached and a revisit can never bring them back. `forgetLastSaved` should clear the cache too.

Two things the wiring must handle. The cached row may have been deleted since, so the touch has to report whether it changed a row, and capture must fall back to a normal insert when it did not. And a bumped `updated_at` widens the row's span in range queries, which use `coalesce(updated_at, timestamp)`, so a screen seen at 9:00 and again at 11:00 shows as one moment covering both times rather than two separate moments.

## 2026-12-12: The empty search page offers your recent web searches

An empty page with only "Type a word" gave people nothing to start from. The topics a person searched the web for are the best guess at what they want to find again, and Recall already lists them through `/v1/searches` for Claude. The page asks for at most 8 from the last day, after the filters load, and shows them as buttons that fill the box and search. If the call fails or nothing was searched, the page looks as before, so this can never block searching. It never shows once a search has started, so it does not replace results a person asked for. The page only opens when the person asks for it, and these searches are already in their history, but they are now on screen without a search, which matters during a screen share.

## 2026-12-12: The default data folder moves to Application Support

The default was `~/Recall`. macOS file systems ignore case, so a code checkout at `~/recall` and the data folder were the same folder: Recall wrote its database into the checkout, and `uninstall.sh --delete-data` would have deleted the code. The default is now `~/Library/Application Support/Recall`, where app data belongs.

Nothing is moved. An install that already has `~/Recall/recall.db`, and no `recall.db` in the Application Support folder, keeps using `~/Recall`. The rule looks at the database, not the folder, so an empty Application Support folder (a half-finished first launch, a restore) cannot hide the old history, so no history is lost and no file is copied while the app may be writing it. A `~/Recall` that holds `.git` is never chosen. `uninstall.sh` picks the folder the same way, and refuses to delete any data folder that holds `.git`.

## 2026-12-05: Addendum to "Store repeated screen text once, write nothing in silence, and keep disk use under a budget"

Review fixes for PR #92.

### The budget never deletes the last day or audio waiting for a transcript

Before, when the database alone was over the budget, every retention run deleted all video and all audio, including a file saved a minute earlier and audio still queued for transcription. The transcript insert for that audio then failed on its foreign key and the words were lost, and the summary said "Recording continues" as if all was well.

Now `StorageBudget.plan` works out the whole step before deleting anything. Video counts as deletable only when it ended more than 24 hours ago. Audio counts only when it ended more than 24 hours ago and has a transcript row (an empty row marks audio with no words). Text counts only before the older of those 24 hours and the start of the oldest audio still waiting for a transcript, and only with `storage.deleteOldTextWhenFull` on. If the deletable bytes cannot cover the excess, the job deletes nothing and says why: either the rest is text that is kept, or the last 24 hours alone are over. Deleting some video to stay over the budget anyway frees space nobody asked for and loses video for nothing. `recall status` prints the same plan in its "Over budget" line, with what to change. Media goes by row id, oldest first, one transaction per row.

The defaults are as the code has them: 50 GB on the heavy tier (this Mac) and 20 GB on the light tier.

`retention run --dry-run` now runs the plan too, leaving out what the age rules would already delete. Text deletion goes through `deleteRecords`, which also removes video and audio rows in that range; their files are now deleted with them. A failure in the budget step no longer throws away the list of what was already deleted: the report keeps it and adds the error.

### A backup before every database upgrade, and no upgrade while an older program holds the file

The owner's real data goes through migration 6, so it gets a copy first. When `RecallDatabase` finds an existing file at an older schema version, it closes its first connection and opens one in SQLite's exclusive locking mode. In WAL mode every connection holds a shared lock on the database file for as long as it is open, so the exclusive open fails with `SQLITE_BUSY` while any other process, an older Recall.app or `recall mcp` for example, still has the file open. Recall then stops with "another process still has it open ... Quit Recall" and changes nothing. That is the enforcement for "quit Recall before upgrading"; the installer's own check only covers a copy running from the install folder. The schema lock file still makes new Recall programs wait their turn, and they now print that another process is upgrading.

With the exclusive lock held, Recall checkpoints the WAL (`TRUNCATE`) and copies `recall.db`, and `-wal` and `-shm` if they are there, to `recall.db-backup-YYYYMMDD-HHMMSS`. The copy is the encrypted file, so it needs the same Keychain key. Before copying it checks that the disk has twice the file's size free. If the check or the copy fails, the partial copy is removed and the open fails with the reason; Recall cannot run on the old schema because its writes use the new tables, so stopping with a message is the only safe choice. The retention run deletes backups older than 7 days, and `recall status` lists them until then.

Migration 6 used to rebuild `moments_fts` with one `'rebuild'` command, which gives no progress. It now fills the index from `moment_texts` in rowid ranges of 1,000, in the same transaction, and reports after each range. The app shows "Upgrading the database: N of M moments (P%)" as its menu state and in `app-status.json`; the upgrading process also writes the progress to `recall.db-upgrading.json`, and `recall status` prints it while the schema lock is held and skips the database. A file left behind by a crash is ignored because the lock is free.

Measured with `UpgradeBenchTests` (`RECALL_UPGRADE_BENCH=out.json`) on a made-up version 4 database of 100,000 moments, about 3,000 characters each (316 MB of text) and 3 vectors of 384 dimensions per moment: the file was 1.18 GB, the upgrade took 30.1 s with a debug build, and the backup was 1.18 GB. A release build should be faster; I did not measure it.

### The trigger that dropped vectors on an unchanged old moment

Schema 4 has a trigger that deletes a moment's vectors when its `text` column changes. Updating a moment saved before migration 6 moves its text into blocks and writes `text = ''`, so the trigger fired even when the text was the same and good vectors were lost. Migration 5 now drops that trigger and adds one that fires only on a window title change. `MomentStore.update` already deletes the vectors itself when the text changes. Migration 5 is not on `m2-integration` yet, so I changed it in place rather than adding a migration 6.

### Every chunk of a long moment is embedded

The block chunker kept at most 16 chunks. Its chunks aim at 60% of the model's room, so 16 of them cover about 11,000 characters, less than the old overlapping chunker's 16 (about 16,000). The tail of a long page was never in meaning search. I removed the cap rather than documenting it, because the sharing makes the cost one-time: an unchanged chunk is never embedded again. Cost in the bench hour: chunks sent to the model 1,474 before, 1,723 after (17% more, all in the document scenario, whose moments run past 16 chunks); database 5,058,560 bytes before, 5,345,280 after (6% more). A 20,000-character moment now has about 29 chunks and 29 vectors of 1.5 KB. The 16 fixed keyword queries return identical results before and after in every scenario.

`MeaningFixtureTests` (`RECALL_MEANING_FIXTURE=out.json`, runs bge-small from the model folder) is the made-up version of the stew report. Query "a hot meal of meat and vegetables", hybrid mode: a recipe page with a sentence about beef stew ranks above a Finder row of file names, best chunk similarity 0.661 against 0.445. I could not reproduce the reported order with a short page on either chunker (the old chunker gives the stew page 0.634). With the stew sentence at the end of a 20,000-character page, the capped chunker never embeds it: best similarity 0.451, a hair over the Finder row's 0.445, and the snippet is boilerplate. Without the cap it is 0.664 with the stew sentence as the snippet. The test fails on the capped code on that snippet check. "Slow cooked beef dinner" behaves the same.

The 200-character overlap stays gone, as written above: screen text is split at line ends, so a sentence on one line is never cut in two, and an overlap would move with the text and break the sharing.

### Call mode and quiet speech

The README now says that call mode keeps system audio only around speech, so music or a video with no talking is not saved, and where the gate sits: -55 dBFS and 10 dB over the noise floor per 30 ms frame, 0.15 s of such frames, and a Silero probability of 0.5 in one 256 ms window.

### Lines over 2,048 bytes

They are cut at fixed byte counts, so an edit early in such a line makes every later piece new. Filed as #94.

### Slower tests

The suite went from about 12 s to 47 s on this branch. The worst was `anHourOfAnUnchangedScreenKeepsOneFrameAndWritesNoFile` at 47 s: every frame compared its 160 by 90 thumbnail twice, element by element. The recorder now compares once, the comparison walks raw buffers, and identical thumbnails return at once through `memcmp`; the test uses a small frame. The chunker trimmed its 1 second pre-roll with `removeFirst` on every 30 ms frame, moving 16,000 samples each time; it now trims when the buffer reaches twice the pre-roll and once more when a chunk opens, so the chunks are the same. Full suite: 46.9 s before, 17.3 s after the merge (903 tests). The longest test left is `tenMinutesOfAQuietRoomWriteNothingAndNeverAskTheSpeechCheck` at about 13 s under parallel load, which pushes 631 s of audio through the detector.

## 2026-12-12: Second round of review fixes for PR #92

### The budget cuts the oldest text across screen text and speech together

The budget worked out how many text records to delete from moments and transcripts together, then looked for the cut date among moments only. With few moments it found no date and deleted every text record older than a day; with a date, it also deleted every transcript before it. The cut date is now the time of the Nth oldest record across both kinds, so the run deletes about the number it worked out and no more. Tests: a history that is nearly all speech and 10% over, and a folder 1% over with old speech and newer screen text.

### A pause discards audio that a speech check or a stop was still holding

If a stop was saving its last chunk and waiting for the speech check when the user paused, the pause returned without marking that audio as discarded. While the app stayed paused a later step happened to delete the chunk, but pause then resume before the check answered left the chunk saved and transcribed. A pause now counts as a discard, so the waiting save gives up, and the saving loop checks again before each chunk. Three tests cover it. One pauses and resumes while a stop is saving its last chunk. One delivers 95 seconds in a single piece, which makes three chunks, pauses while the second waits for the speech check, and finds only the first chunk saved. Both fail without their fix. The third pauses and resumes during the saving loop with audio that arrives in small pieces.

### A delete also deletes the copies made before an upgrade, and they count toward the budget

The copy of the database made before an upgrade is kept for 7 days and is readable with the same key. Deleting a time range left the copy alone, so the deleted text was still on disk. Rule: any delete of a time range removes every such copy. A copy that still holds what the user deleted is worse than no copy. The delete report says so, and says which file to remove by hand if one could not be removed. The budget's own text deletion uses the same call and so removes them too.

Disk use now includes those copies and the database's write-ahead log, and `recall status` shows each when it is not empty. When the folder is over budget, the retention run removes the copies first, before any recording. The write-ahead log grows and shrinks with every write, so the budget run merges it into the database before each measurement; otherwise its own deletions would look like growth.

### A database from an earlier build of this branch still opens

Before main took schema version 5 for the embedding queue, this branch used 5 for shared text. A file written then is at version 5 with `text_blocks` and no queue, and step 6 would have failed on it at every launch. At version 5, if `text_blocks` exists, the upgrade now adds the embedding queue instead. Only throwaway test data should be in that state.

## 2026-12-12: Status says how long system audio was shut off and how the privacy checks ran

A ten-minute call test lost 98 seconds of system audio, but the counters showed 11 seconds dropped. Two things were missing.

### Time with every app left out is counted

When a rule silences system audio, Recall tells macOS to leave out every app, and macOS then sends no samples at all. The hold counters only count samples that arrive, so the largest losses were invisible. The "system audio hold" line in `recall status` now ends with the time spent with every app left out, by reason, for example "98.0 s with every app left out (survey loud 84.0 s, list change 14.0 s)". Each stretch is also written to the audio log when it ends. A stretch started by a check now carries that check's reason; before, it kept whatever reason was set last.

### Slow and missing checks are logged

In the same test no privacy check started for about ten seconds, on the audio side or the video side, and nothing in the log said why. Both loops now time each check with one shared `SurveyWatch`:

- A check that takes 3 seconds or more writes one log line with the time of each step: window list, privacy check or reading windows, sound processes, filter update.
- A wait of 3 seconds or more between the start of one check and the next writes "none started for N s". The video loop only counts a wait during which at least two frames arrived, because it does not check a still screen.
- `recall status` shows the longest wait, and a check that has been running for 3 seconds or more with the step it is in.

Nothing here changes what is recorded or silenced. The lines hold durations and step names only.

### Status says when a browser window is probably on another Space

`recall status` and the menu already listed a browser's windows "in doubt" with the facts about each. A reader had to know that "not on screen, Accessibility did not list it" means a window on another Space. The line now ends with a plain sentence when that is the likely case: the window is probably on another Space, Recall cannot read a window there, and system audio is silenced whenever that browser plays sound. A window counts when it is not on screen, not known to be minimized, at the normal layer and size, and Accessibility did not list it. Issue #207 has what was tried to read such windows and why it was dropped.

## 2026-12-12: Rare menu items go in submenus

The menu had grown to about 20 items in one list, and the ones people use every day (search, pause, the switches) were hard to find among the ones they use once (permissions, the data folder) or rarely (timed pauses, deleting recent history). Timed pauses now sit under "Pause for", the three delete choices under "Delete recent", and Start at login, the permission items and Open data folder under "Settings". Deleting is one level deeper on purpose: it cannot be undone, and it still asks first. The status lines stay in the top level, because they are how a person sees that something is wrong.

## 2026-12-12: `recall search` cleans captured text again

`recall search` moved from `SearchResultFormatter` to `SearchItemFormatter` when audio joined the results, but only the old formatter called `TerminalText.clean`, and its tests kept passing against code the CLI no longer used. `SearchItemFormatter` now cleans the app name, window title, address, speaker and snippet the way the terminal text entry above describes, the old formatter is gone, and the tests check the formatter the CLI prints with.

## 2026-12-12: CI builds the app bundle only on main and starts from a saved build folder

On 2026-12-12 twenty-five pull requests were open and GitHub ran about five macOS jobs at a time, so a pull request waited far longer than its nine and a half minutes of work. Three changes cut the work per run and the number of runs.

- `Build Recall.app` runs only on a push to main. It compiles the whole package a second time in release mode and took 4.4 of the 9.5 minutes. A packaging break now shows on main one merge later, where it blocks nothing that was already tested. Anyone who changes `scripts/`, `Package.swift` or bundled resources runs `scripts/build-app.sh` before pushing.
- Every run restores `.build` from the newest main run with the same `Package.resolved`, so the dependencies are not compiled again. Only main saves it, after the tests and before the release build, which keeps the saved folder to the debug build.
- Main runs share one group and a newer one cancels the older. When several merges land together, only the newest main commit is built to the end. A broken merge in the middle is still caught, because the newest commit contains it.

A runner on our own Mac would be faster, but this repository is public and a pull request from a stranger would then run code on that Mac.
## 2026-12-12: Open search… turns the local server on

Choosing Open search… with the server off used to show an alert that said to turn on Local server and choose Open search… again. The person had already said what they wanted, so now Open search… turns the server on, exactly as the Local server switch does (it saves `server.enabled` in `config.json` and the checkmark shows it), and then opens the page. The open is queued behind the start, so it never races it. If the server cannot start, the switch's own alert explains why and the page does not open. The server stays on afterwards: it only listens on 127.0.0.1 and needs a token, and turning it off again on its own would surprise people who also use it from Claude. The alert for a server that is on but not running (for example, its port is taken) stays.

## 2026-12-12: The menu bar icon can be hidden by macOS, so Recall says so and needs no menu

On a Mac with a full menu bar and a notch, macOS 27 put Recall's status item in its overflow section behind «. Nothing was drawn, the app said nothing, and three controls existed only in the menu.

### Recall reports when its icon is not showing

`StatusItemController` asks the status item's window whether it is visible, not fully covered, and on a screen. The answer is checked when the window's occlusion changes and every 5 seconds. A hidden icon is reported only after it has stayed hidden for 5 seconds, so a menu bar that slides away for a moment does not flip the state. `recall status` prints a "Menu bar" line with where to look, and the welcome window shows the same note. A full-screen app also hides the bar, and Recall cannot tell that apart from overflow, so the line names both.

What this could not be tested against: the real overflow section. The window checks are the public signals AppKit offers; whether macOS 27 reports an overflowed item as not visible has to be confirmed on a Mac with a full bar.

### A drawn icon instead of a bare system symbol

The status item was a plain SF Symbol such as a pause circle, which looks like any media control. It is now a ring with an arrow going back round it, drawn in code as a template image, with the state inside: dot, two bars, padlock, `!`, X or three dots. Call mode still adds the small phone. The app bundle had no icon file, so Settings and the permission lists showed a blank; `scripts/build-app.sh` now draws `AppIcon.icns` with `scripts/make-app-icon.swift` and names it in Info.plist. Drawing it at build time keeps a binary out of the repository.

### Commands for the menu-only controls

- `recall server on` and `recall server off` write `server.enabled` to `config.json` and, if the app is running, ask it to apply the change now.
- `recall quit` asks the running app to quit and waits for it. `recall` had no way to stop the app before; a signal would have skipped the orderly stop that saves the open video and audio.
- Start at login already had `recall login-item enable` and `disable`.

The CLI reaches the app the way pause and call mode do: it writes a request with a time into `control.json`, which the app watches. The app ignores a request that was already in the file when it started and any request older than a minute, so a `recall quit` sent to a dead app cannot quit the next one.

## 2026-12-12: Return cancels a delete

The "Delete the last N minutes?" alert made Delete the first button, so Return deleted, and the button looked like any other. On a real Mac that is one stray key away from losing history that cannot be brought back. Cancel is now the first button, so Return cancels, and Delete is marked destructive so macOS draws it in red. Deleting takes a click on Delete.
## 2026-12-12: A shortcut opens the search page from any app

Searching your history is the thing Recall is for, but it took a trip to the menu bar. Control-Option-Command-F ("find") now opens the search page from any app, next to the pause (R) and Call mode (C) shortcuts, so all three share one easy-to-remember chord and none is likely to clash with an app's own. It runs the same action as the menu item, so it also turns on the local server when it is off, and does nothing while the database is not open, when the menu item is greyed out. It is set as `hotKeys.search` in `config.json`, and `""` turns it off. The three shortcuts must all differ, and the error names the later one, as before.

## 2026-12-12: The empty search page shows where you left off

Coming back to work after a break, the first question is usually "what was I doing?", not a search. The empty page now lists the last 5 places from `/v1/activity` (the past two hours) above the recent web searches. A place is an app, or an app and page address without its query, so a window whose title keeps changing (an unread count, an unsaved marker) shows once, and the search page itself is left out. Each one is drawn like a search result and opens the same detail panel ten seconds before that window was last seen (so the frame shown is still that window, not the next one), so a person sees the screen and the conversation from that moment. It uses only titles and addresses the page could already show, and like the recent searches it never replaces a search the person has started.

## 2026-12-12: Return does not start recording from the welcome window

"Start recording" was the welcome window's default button, so a Return pressed while the window had focus, for example while typing in another app as the window opened, started recording. On a real Mac, recording started about 8 seconds after the window appeared with nobody clicking. Starting to record should always be a deliberate click, so the window has no default button now. Skip and closing the window still keep Recall paused.

## 2026-12-12: The welcome window wraps its text and names its buttons for VoiceOver

On a real Mac the welcome window cut the permission descriptions, the Quit & Reopen note and the Connect to Claude line short with "…", because SwiftUI gave each row one line beside its button. The rows and the window now take their full height (`fixedSize(horizontal: false, vertical: true)`), so every sentence wraps. VoiceOver read three identical "Allow…" buttons and unlabeled circles; each button now says which permission it is for, and each circle says "Allowed" or "Not allowed yet".

## 2026-12-12: The welcome window says how to delete everything without Terminal

The privacy box told people to run `scripts/uninstall.sh --delete-data`, a script in the source folder that someone who downloaded Recall.app never sees. It now says to open the data folder from the menu, quit Recall and move the folder to the Trash. Everything Recall recorded is in that folder, so this deletes all of it; Recall starts with an empty history next time. The uninstall script still exists for removing the app and its Keychain keys too.

## 2026-12-12: The welcome window ends by showing how to search

"Start recording" used to close the welcome window, and nothing told a new person what to do next, so the first time they saw Recall work was whenever they thought to look. Now the window changes to a short "Recall is recording" page that names the search shortcut (taken from the registered hot key, so a changed or turned-off shortcut is shown correctly or not at all), tells them to search for something in a minute, and offers Open search. Closing the page or choosing Done just closes the window. Open search does what the menu item does, so it turns the local server on if it is off. On a first launch the database opens in the seconds while the person reads the permission steps; in the rare case it is not open yet, Open search does nothing, as the greyed-out menu item would, and the shortcut on the page still works later. "Skip for now" still closes the window at once, because recording stays paused.

## 2026-12-12: The welcome window copies the Claude command in place

On a real Mac, "Connect to Claude…" in the welcome window seemed to do nothing. It opened a separate alert with the command, and from a SwiftUI button in an accessory app's window that alert can come up behind the window or not take focus, so a person sees no change. The button now copies the command at once and shows it in the row, with "Copied. Paste it into Terminal and press Return." There is no second window to lose, and the person can read what they are about to run. The menu item keeps its alert, which opens from the menu where nothing covers it.

## 2026-12-12: The welcome window shows what Recall just saw

The "Recall is recording" page said Recall was working, but a new person had to take that on trust. While the page is open, it now asks every 2 seconds for the newest window seen in the last minute and shows it, for example "Recall just saw Safari: Pricing – Wispr Flow". Switching to another app and back shows the line change, which is the quickest proof that recording works and what it keeps. Until then it asks the person to switch to another app and come back, because Recall's own window is the one in front. It reads the 5 newest moments of the last minute off the main thread, with a query bounded on the timestamp index so it stays cheap on a large history, skips moments from Recall's own bundle, shows the title as stored (already redacted), and stops when the page closes.

## 2026-12-12: A pure ranker for what you've been reading

The first step of "What you've been reading" is `ReadingRanker` in RecallKit, with nothing wired to the server, MCP or menu yet. It takes the raw web searches as (query, date) pairs, because the existing web search list drops repeats and repeats are the signal. Each query becomes a set of words: lowercased, split on anything that is not a letter or digit, small English stopwords and one-letter words dropped, and a tiny suffix stemmer applied ("running shoes" and "run shoe" both become run, shoe). Queries whose word sets have a Jaccard similarity of at least 0.5 are joined with union-find. A cluster scores the sum of 0.5^(age in days / 3) over its searches, so a search loses half its weight every 3 days and something searched once yesterday can beat something searched three times last week. Each cluster carries its most searched query as the label (newest wins a tie, then alphabetical), its distinct queries newest first, a count, the last search time and the score; clusters sort by score, then newest, then label, so the order never depends on input order. The name avoids "Topics" because Claude's own memory uses that word. Pages opened after a search and dwell time from the idea list are left for a later step.

## 2026-12-12: A zero "important usage" free-space reading falls back to plain free space

macOS sometimes reports 0 bytes for `volumeAvailableCapacityForImportantUsage` while the disk has room (seen on the CI runner: "needs about 0 MB free and the disk has 0 MB"). That made the pre-upgrade backup refuse to run and failed the upgrade tests at random. A reading of 0 now falls back to `volumeAvailableCapacity`. A disk that is really full still fails, either here or when the copy itself fails.

## 2026-12-12: The CLI's search-page link request uses the default timeout

`SearchPageLink.request` had a 5 second timeout. A refused connection fails at once whatever the timeout is, so the 5 seconds only ever fired when the server had accepted the request and was slow to answer. Then it reported "Nothing answers", which was wrong. In CI, where about 1,300 tests run at once and simple tests take up to 50 seconds, the server's handler sometimes waited longer than 5 seconds for a thread, and `theCLILinkComesFromTheRunningServer` failed at random. Every other server test uses URLSession's default 60 seconds, and so does this request now. The server's own 120 second handler deadline still bounds a stuck request.

## 2026-12-12: `recall mcp` keeps who connected in its own status file

`recall status --claude` answers "did connecting Claude work?". `recall mcp` saves the client name from `initialize` (`clientInfo.name`, control characters removed, at most 80 characters), the time it connected and the time of its last tool call in `claude-status.json`. It is not in `app-status.json` because Recall.app rewrites that file every 30 seconds from its own memory and would drop fields written by another process. Only the stdio server records; the HTTP `/mcp` route passes no activity, so its clients are not counted yet. When several assistants run `recall mcp`, the last one to connect or call wins, which is enough to answer "did it work". The per-call log of the "What Claude saw" idea comes in a later PR.

## 2026-12-12: `recall connect` runs `claude mcp add` itself

Connecting Claude was a copy-and-paste step. `recall connect` finds `claude` on PATH and runs `claude mcp add` with the same arguments the app's Connect to Claude command shows, so `ClaudeSetup` moved from RecallApp to RecallKit and gained `arguments`. It runs `claude` directly with an argument list, not through a shell, so folder names with quotes or spaces need no escaping. It registers the `recall` next to the running binary, with symlinks resolved. Inside Recall.app `Bundle.main.executableURL` is the app's own `RecallApp`, not `recall`, so it takes that folder and appends `recall`; the install.sh link then registers the signed copy inside Recall.app. It warns when that copy is not inside an app. It does not remove an existing `recall` entry; if `claude mcp add` fails it says how to remove it. The .mcpb bundle waits for a check on a Mac that a bundle can start the signed `recall` without a Keychain prompt.

## 2026-12-12: A `standup` MCP prompt built from the day recap

The MCP server now offers prompts (`prompts/list`, `prompts/get`) with one prompt, `standup`. It takes an optional `date` (default: yesterday in the user's time zone), reads the same text `get_digest` returns for that day (the written digest if there is one, otherwise the recap of apps, windows and searches with no screen text), and puts it after a short ask: draft what I did, what is next, and blockers, and ask rather than guess. It reuses `digest`, so it has the same date checks and the same size. The idea list also had a nightly encrypted digest; that is a separate change and needs a schema decision, so it is not here.

## 2026-12-12: The WAL file is checkpointed every 1 MB and trimmed to 1 MB

anjali's 21-minute end-to-end test found `recall.db-wal` at 3.2 MB next to a 1.9 MB `recall.db`. That was SQLite's default behavior: it checkpoints after 1,000 pages (about 4 MB with 4 KB pages) and never shrinks the file, so the WAL alone could sit at 4 MB or more, and grow past that while a reader held a snapshot. Each connection now sets `wal_autocheckpoint = 256` (about 1 MB) and `journal_size_limit = 1048576`, so the WAL is merged after about 1 MB of writes and truncated back to 1 MB after each reset. The cost is a checkpoint about four times as often. Each one is a small sequential write, and Recall writes a few KB per moment, so that is roughly every few minutes when busy.

## 2026-12-12: The heavy tier records video at half resolution too

anjali's end-to-end test asks that 20 minutes of normal work grow the data folder by less than 5 MB. In the 21-minute run, video alone was 5.0 MB (about 15 MB an hour) at the heavy tier's full Retina resolution. anjali chose to halve it: the heavy tier now uses `resolutionScale` 0.5, like the light tier, which on a Retina screen is the screen's point size, so text stays readable. The light-tier rows of the November measurement suggest about a third of the bytes. The heavy tier keeps 1 frame per second, 14 days of video and the bigger budget. Anyone who wants exact pixels can set `visualRecord.resolutionScale` to 1.0 in config.json. This replaces the "near-native resolution" default from the milestone 2 entry.

## 2026-12-12: The current-context note is 2 KB, says what it left out, and skips noise

In anjali's end-to-end test, `get_current_context` claimed "Last 30 minutes" but its 1 KB cap ended the note 8 minutes after recording started, without saying anything was cut. Some lines were also wasted: "SecurityAgent: Untitled", "ChatGPT: (untitled)", and a Google results page listed next to the search line for the same query. The cap is now 2,048 bytes (about 500 tokens, a quarter of the 2,000-token budget for the whole test). When older lines do not fit, a last line says how many were left out and which tools list them, and that line counts toward the cap. Windows titled "", "Untitled" or "(untitled)" are skipped. A page is skipped when its address is a search address, its host is a search's site and its title contains that search's query, since the search line already says it.

## 2026-12-12: The search page says when Recall is paused

People opened the search page while Recall was paused and saw an empty page with no reason. `GET /v1/recording` returns `control.json`, the same state `POST /v1/control` returns, and counts an unreadable file as paused, as recording does. It needs the token like every other endpoint and reads one small file. The empty page asks for it with the starting points: when Recall is paused, the status line says so and names Resume recording in the menu. When it is recording but nothing was seen in the last 2 hours and nothing was searched in the last day, the status line says that, so an empty page reads as quiet, not broken. A failed call leaves the page as before.

## 2026-12-12: The Connect to Claude alert shows the command in a monospaced field

The command sat at the end of the alert's message in the proportional system font, wrapped mid-path and hard to read or check. It now sits under the message in a small monospaced label that wraps at 320 points and can be selected, so a person can read it, select part of it, or press Copy Command as before. The command moved out of the message into this field; the buttons are unchanged.

## 2026-12-12: Window titles drop the browser's own name before Claude sees them

Chrome titles its windows "<page> - Google Chrome - <profile name>". In anjali's second end-to-end run that put a blank tab through the untitled filter as "Untitled - Google Chrome - Anjali", and every Chrome line in the context note and the day recap carried the same suffix. `DayRecap.title(_:app:)` now cuts a title at the last " - <app name>", so "Write-Ahead Logging - Google Chrome - Anjali" becomes "Write-Ahead Logging". It is used before the untitled check and for display in the current-context note and the recap's window list. Titles without that suffix are unchanged. The stored title is not changed, so search still matches the profile name if someone types it.

## 2026-12-12: Recap window lines say how long the window was on screen

The day recap listed each window with its first and last sighting, "13:07 to 13:23". In anjali's end-to-end test, Claude read that line for a page opened twice, 16 minutes apart, as one 16-minute visit. Each window line now also gives the dwell estimate that already ranks the list, "13:07 to 13:23 (about 3 min on screen)", rounded to minutes, or "under a minute on screen".

## 2026-12-12: The subsystem line follows pause and resume

The lifecycle coordinator worked out the "Subsystems" line in `recall status` only on lifecycle events (start, sleep, wake, lock) and read pause from control.json at that moment. A pause or resume between those events left the line stale. In anjali's end-to-end test the app started paused, `recall resume` started recording, and the line kept saying "paused" for the whole run. The app now calls `LifecycleCoordinator.controlChanged()` whenever control.json changes, which works the line out again from the current switches.

## 2026-12-12: Transcript output is cleaned like search output

`recall transcript`, `recall transcript --search` and `recall transcribe` printed speaker labels, transcript text and snippets as stored. PR 218 made `recall search` pass captured text through `TerminalText.clean`. Transcripts now get the same treatment, so a speaker label or transcript text with an escape sequence (for example from a renamed speaker or an imported file) cannot clear the screen or retitle the terminal. JSON output is unchanged because JSON escapes control characters itself.

## 2026-12-12: Screen text and transcripts are kept 90 days

Text was the only data that never expired. On a real Mac it grew about 44 MB a day, so about 16 GB a year. anjali chose 90 days, which caps it near 4 GB at that rate. The retention job deletes moments and transcripts that started more than `storage.textRetentionDays` (default 90) days ago, then optimizes the search index so the space is reused. The setting allows 1 to 3,650 days, like the audio and video settings.

## 2026-12-12: `recall status --tables` shows where database bytes go

Text and search data grow about 44 MB a day on a real Mac, and nothing says which table it lands in. The database is encrypted, so the only way to look is through `recall`, which has the Keychain key. The flag prints bytes per table and index from `dbstat`, row counts, text block characters, and moments per app over the last 24 hours. It prints no saved text, titles or addresses.

## 2026-12-12: A wide-spaced card followed by one more number is masked

A card typed in wide columns (`4242      4242      4242      4242      1234`) was left alone, because a run of same-width columns looks like a table. Now the card is masked when its four groups of four open the run and exactly one number follows it, on the same line or the next. Longer runs of 4-digit columns, and rows that start with another number, are still treated as tables, so tables of years and amounts stay readable.

## 2026-12-12: Frames stop when the front app has no bundle ID

The front-window check used to record when it could not name the front app (no bundle ID, or the process had gone). Then the exclusion and private-window rules were never checked for that window. It now drops the frame with the reason `unidentifiedApp`, unless the capture filter already leaves the window out. Apps without a bundle ID are rare, so little is lost, and nothing unchecked gets stored.

## 2026-12-12: Private-window title checks are remembered by title

On a real Mac at idle, `ExclusionList.isPrivateWindow` was the largest single stack in the app (545 of 8,121 samples). The window survey runs every 2 seconds and checks every window title against about 30 markers with a locale-aware comparison. Window titles rarely change between surveys, so each answer is now remembered by title in one shared memo. The memo resets when the markers change and when it holds 4,096 titles. The answer for a title is the same as before, so nothing that was left out is now recorded.

## 2026-12-12: get_current_context names the last three work sessions

`SessionSplitter` was merged but never called, so Claude got a list of windows and had to work out the sessions itself. `get_current_context` and `recall context` now open with up to 3 sessions from the last 4 hours, newest first, each with its start and end time and the splitter's name. The splitter reads only app, title, address and times, so the moments are loaded without their text. The session lines are a few hundred bytes and stay inside the same 2 KB note; window lines are cut first when it is full.

## 2026-12-12: A scrolling window stays one moment and keeps the lines that scrolled away

On a real Mac, 88% of moments came from one Claude chat window. Each reply scrolled the top lines off screen, so every capture became a new moment holding almost the same text. The search index stored each copy again and was 3.2 times the size of the deduplicated text. Now, in the same window and within a minute, a screen that shares at least half of its lines with the previous one updates that moment. Lines that scrolled away are kept, after the lines now on screen, so the moment still finds every word it held and the start of its text is what is on screen now. A merged moment stops growing at 20,000 characters, and the next screen then starts a new one.

## 2026-12-12: The search indexes use FTS5 secure-delete

Updating a moment deletes its old text from `moments_fts` and indexes the new text. FTS5 normally records a delete as a marker and keeps the old entries until segments merge. A chat window that updates one moment every few seconds left most of its old copies in the index: in a model of 60 updates to one growing moment, the index grew to 14 times the text. With `secure-delete` on, a delete removes the old entries at once, and the same model stays at 1.5 times the text. Schema version 7 turns it on for `moments_fts` and `transcripts_fts` and runs one `optimize` to drop the markers already there. It is a schema step so it goes through the normal upgrade: backup first, exclusive lock, one transaction. Deletes cost a little more, and deleted text no longer lingers in the index until the next purge.

## 2026-12-12: CI runs on main are no longer cancelled by the next merge

Pushes to main shared one concurrency group with `cancel-in-progress`, so each merge cancelled the run for the merge before it. On 2026-12-12, the four main runs between 20:33 and 20:51 UTC were all cancelled, so none of those merged commits was checked on main. Main runs now queue and finish. Pull request runs still cancel older runs on the same branch, because only the newest push matters there.

## 2026-12-12: Session names leave out the app and browser profile

On the Mac run a Chrome session was named "google anjali chrome", because every Chrome title ends in " - Google Chrome - <profile>" and those words appear in every moment, so they won the score. The splitter now cuts a title at its last " - <app name>" and drops words of the app name before using it, the same suffix rule DayRecap.title uses. The app is already its own feature, so the title words were counting it twice.

## 2026-12-12: Date words Claude actually sends

On the Mac run, Claude called get_digest with "today" and get_recent_activity with "3d ago", and both came back as errors, so it spent a call to learn the format. get_digest now reads "today" and "yesterday" as the local day, and the since parser drops a trailing "ago". Other words are still rejected so a typo cannot quietly pick the wrong day.

## 2026-12-12: get_recent_activity answers Claude in plain lines, not JSON

In the Mac e2e run, Claude asked "what have I been working on?" and called get_recent_activity. Its 20-window JSON answer was 3,239 bytes, about 1,670 tokens, more than half of all the Recall text Claude read, and it pushed the total over the 2,000-token limit. Most of those bytes were JSON keys, quotes and full ISO timestamps. The MCP tool now returns one line per window, like get_current_context: first seen with the date, last seen, app, title without the " - App" suffix, and host. The REST endpoint still returns JSON.

## 2026-12-12: get_current_context says what the user is researching

`ReadingRanker` was merged but never called. `get_current_context` and `recall context` now list up to 3 search topics from the last 3 days, ranked by `ReadingRanker` (recency-weighted count, similar queries joined), each with its search count and last day, the label cut to 60 bytes so the block stays under about 400 bytes. The searches are read with `searches(repeats: true)`, so the same query on two result pages counts twice. The block sits between the sessions and the recent lines, so the 2 KB cap still trims recent lines first. When the last 4 hours have no sessions, the note shows the sessions of the last day with activity (found from the newest moment before the 4-hour window, read from the start of that day), so a Monday-morning call still says what Friday was about. Everything runs only when the tool is called and nothing new is written to disk.

## 2026-12-12: A search is listed once, when it first appears

On the Mac run, get_current_context listed searches from earlier in the day as new at 16:22, because an old results tab was looked at again. A search's time is the last time its results page was seen, so any revisit made it look fresh. The note now leaves out a search of the last 30 minutes when the same query was already seen in the 3 days before, the span the Researching block reads. A real repeat search of the same words is left out too; it still counts in the Researching block.

## 2026-12-12: A shorter day recap for get_digest

On the Mac run, "what have I been working on?" took three calls and 1,531 tokens, and get_digest for today was 1,039 of them (2,110 bytes). The recap now lists the 8 windows with the most time on screen, not 12, and each line gives only the minutes on screen. The first-to-last-seen span is gone from window lines: the section is already ranked by time on screen, and that span misled when a tab was glanced at in the morning and again in the evening. The Apps section still gives each app's first and last time, so the day's shape is kept.

## 2026-12-12: The current-context note is at most 1,300 bytes

The target is one `get_current_context` call of at most 600 tokens that answers "what have I been working on?". On the Mac run a 937-byte note was 407 tokens, about 2.3 bytes a token, because times, app names and punctuation tokenize densely, so the old 2,048-byte cap could reach about 900 tokens. The cap is now 1,300 bytes, about 565 tokens at that rate. Sessions and search topics come first and are not cut; the recent window lines are trimmed from the oldest, and the last line still says how many were left out and which tools list them.

## 2026-12-12: Updating a moment rewrites only the block links that changed

A CPU profile on the Mac, taken while the user was active, put `MomentStore.replaceBlocksWithStaged` under `update` at 12% of busy samples. An update wrote every block link again as a staged copy, deleted the old links (each delete runs the release trigger) and renumbered the staged ones, which changes every primary key. Since a growing chat now updates one moment in place, that ran on every reply. Now an update reads the old block ids, changes only the positions whose block differs, adds or trims the tail, and drops a replaced block only when nothing else links to it. A chat that grows by one reply writes one or two links instead of all of them. The update still splits and hashes the whole text and re-indexes the whole FTS document, so its cost stays in proportion to the text; this removes only the link rewrite the profile flagged.

## 2026-12-12: macOS password prompts are never recorded

The Mac test found the text of Keychain and admin password prompts saved as moments under SecurityAgent (the prompt's message, not the password). SecurityAgent (`com.apple.SecurityAgent`) is now skipped in code, for screen text and for the video (`effectiveBundleIDs`, which the video filter also reads, so its child processes are left out too), not added to the default list, because the list is saved in each user's config and an existing install would never pick up a new default. A user cannot turn this off; nothing in a password prompt is worth keeping.

## 2026-12-12: A search's time is when it was first made

In the 20-question benchmark, "what did I search right after the SQLite search?" got the wrong answer because the SQLite search, repeated later, was listed only at its later time. Two things moved a search's time to its last sighting: `pageAddresses` dated each page by the newest moment showing it, and `searches` kept the newest of several pages with the same query. Now a page is dated by the first moment showing it, and a query listed once keeps its earliest page. The list is still newest first, by that first time. The Researching block, which counts every page, is unchanged except that each page is dated by its first sighting.

## 2026-12-12: A timeline or transcript page holds about 4,000 characters

In the 20-question benchmark one `get_transcript` call returned 32,840 bytes, about 14,800 tokens, for "what was said in the last conversation?". The page text budget was 32,000 characters. It is now 4,000, which with the JSON around each entry is about 2,500 tokens for short speech segments. A page still holds at least one entry, and `hasMore` with `nextSince` or `nextUntil` reads the rest. The tool description says how to page and suggests a short `since` for the latest talk, since the transcript reads oldest first.

A smaller budget made one old edge reachable: the timeline's `nextUntil` is rounded down to the second plus one, so a page that stopped inside a second sent the next request back to the same entries forever. A page now never ends inside a second when it is cut by the text budget; it takes the rest of that second's entries, a few at most at one capture every 2 seconds.

## 2026-12-13: The local server's off line names the menu item

When the server was off, the menu showed "Local server: off. Turn it on in the Recall menu", which pointed at the menu it was already in without naming the item. The same line also shows in `recall status`. It now says "off. Choose Local server (search page) in the Recall menu, or run `recall server on`", so it names the exact item and works in both places.

## 2026-12-13: Say Claude Code wherever Recall sets up Claude, and suggest a first question

The menu said "Connect to Claude…" and the welcome window said "Connect to Claude", but the command both give is `claude mcp add`, which only Claude Code runs. The menu item, its alert, the welcome row and the `recall status --claude` hint now all say Claude Code. Claude Desktop still works through its own config file, as the README explains; the app does not set it up. After the command is copied, the welcome row suggests a first question, "What have I been working on?", so a person can check right away that the connection works. The privacy box said "Nothing is sent anywhere" just under the Claude row; it now says "Nothing is sent anywhere unless you connect Claude", because once connected, Claude Code or Claude Desktop sends Recall's answers to Claude. The README's privacy line says the same.

## 2026-12-13: The welcome window says what Skip for now does and marks Start recording

On a real Mac, "Skip for now" closed the window with no hint that Recall stays paused. The footnote next to the buttons now says that on the first launch Skip for now leaves Recall paused until Resume recording is chosen in the menu (on later opens, when a permission went missing, Recall is already recording and skipping leaves it so), in place of the old "change it any time" line. "Start recording" uses the prominent button style so it reads as the main choice. It still has no Return shortcut, so pressing Return in the window does not start recording by accident.

## 2026-12-13: The video plan checks only the title of an included app's window

`CaptureFilterPlan.make` asked `exclusionReason` about every window of every included app other than a browser. The app check inside it builds a set and lowercases every excluded bundle ID on each call, and a screen-only idle profile on the M2 Air put `ExclusionList.excludesApp < CaptureFilterPlan.make` at 6.1% of Recall's busy samples. Those windows can never be excluded by app: `leftOut` has already removed every app whose bundle ID equals an excluded ID or starts with one followed by a dot, which covers every case `excludesApp` matches. With no address, the host check finds nothing either. So the plan now asks only `isPrivateWindow(title:)`, which gives the same answer with one exception: an empty string in `excludedBundleIDs` used to leave out the windows of apps that have no bundle ID, and now does not. An empty entry is a typo, not a way to name those apps.

## 2026-12-13: The control file is read only when it changes

The app and `LiveSources` each watch `control.json` every half second, and each tick opened the file and decoded its JSON. A screen-only idle profile on the M2 Air put `RecordingControl.read < observe` at 6.3% of Recall's busy samples. Now each tick only reads the file's modification date and file number, and reads the JSON when either changed. A later profile showed `FileManager.attributesOfItem` cost more than the read it replaced, because it builds a dictionary of every attribute, so the check is now one `stat` call that also compares the size. The file number catches an atomic replace even within one timestamp, and the date catches a rewrite in place. A deleted file changes both, so it still goes back to the defaults. Watching the folder with a file system event source was not used, because the database in the same folder changes all the time.

## 2026-12-13: Remember each running app's browser kind by process

Every window survey asked `BrowserDetection` for each running app's kind, and each answer read the app's `Info.plist` date so an updated bundle would be inspected again. A screen-only idle profile on the M2 Air put that file read and the Launch Services work under it at about 11% of Recall's busy samples. A running process keeps the code it launched with, so its kind cannot change while it runs. `kind(processID:bundleID:)` now remembers the answer per process and bundle ID, and only a new process reads the bundle again. The front-app checks in `AccessibilityReader` and `ScreenPrivacy` ask by process too, so they share that answer. A process whose bundle cannot be found yet is not remembered, so it is retried on the next survey.

## 2026-12-13: A timeline or transcript page is capped by its JSON size

The 4,000-character page cap counted only each entry's text. On the Mac, a three-day `get_transcript` of 154 short entries was 24,151 bytes, about 12,900 tokens, because times, kinds, speakers and streams add about 130 bytes an entry. The cap now counts each entry as `ServerJSON` writes it, up to 6,000 bytes a page, about 2,600 tokens. A page still holds at least one entry and never ends inside a second. Writing each entry as one compact line would cut the size further, but it changes what every client reads, so it is left for its own change.

## 2026-12-13: The Claude Code setup command replaces an older entry

The onboarding re-walk found that `claude mcp add` stops with "already exists" when a `recall` entry is there, and keeps the old entry's path, which after a reinstall can point at a build that is gone. The copied command now starts with `claude mcp remove --scope user recall 2>/dev/null;`, and `recall connect` runs the same remove, ignoring its result, before it adds. The entry is always Recall's own, so replacing it loses nothing.

## 2026-12-13: Screen text rests when the Mac is untouched and nothing changes

An idle profile on the M2 Air (d5da9e1, Chrome in front, nobody at the Mac) spent 23 to 30% of Recall's busy samples walking the front window's Accessibility tree every 2 seconds, only to find the same text. Now, when the last read was unchanged and there has been no keyboard, mouse or trackpad input for 30 seconds (`CGEventSource.secondsSinceLastEventType` for any input), the next read waits 10 seconds instead of 2. Any change or any input goes back to the normal interval on the next read. The cost: text that changes on its own while nobody touches the Mac, such as a chat message arriving, is saved up to 10 seconds later, with that later time. A setting above 10 seconds is never shortened.

## 2026-12-13: The welcome window connects Claude Code itself

The onboarding re-walk found that connecting Claude Code was the one step that needed Terminal. The welcome window's button is now "Connect": it runs the same remove-then-add that `recall connect` runs, through `ClaudeSetup.connect(using:)` in RecallKit, which both share. An app opened from Finder gets a short PATH without the folders Claude Code installs into, so the app also looks in `~/.local/bin` (the native installer), `~/.claude/local`, `/opt/homebrew/bin` and `/usr/local/bin`, and puts the folder it found `claude` in first on the PATH it passes on, so an npm install's `node` next to it is found too. It does not start a login shell, which would run the person's shell setup files. If no `claude` is found or the add fails, the window copies the command and shows it, as before. The menu's "Connect to Claude Code…" keeps its copy alert.

## 2026-12-13: The video asks for fewer frames while the Mac is untouched

A back-to-back idle A/B on the M2 Air (4e0e395, a Finder window in front, nobody at the Mac) put 30 to 50% of Recall's busy samples in replayd and 5 to 11% in LaunchServices' `LSAuthDispatchQueue`. A trace showed both come from the privacy survey's `SCShareableContent` window list, which the refresh loop asked for every 2 seconds, not from frame traffic. Another 4 to 9% was `LumaThumbnail.init`, which runs on every frame. Now the refresh loop checks input (`UserInput`, shared with the screen-text rest). After 30 seconds with no keyboard, mouse or trackpad input, it surveys only when frames are held or 8 seconds have passed since the last survey, and each display stream's `minimumFrameInterval` goes up to 5 seconds through `SCStream.updateConfiguration`. Both go back to normal on the first refresh after input. Frames still wait for a clearing survey: held frames trigger one on the next 2-second tick, so nothing waits for the 8-second gap. While resting, the slow-survey warning does not count the gap as a wait. Surveys on app launch or quit, a new browser window, or a frame from an unjudged window are unchanged. The cost: something that moves on its own while nobody touches the Mac, such as a video playing, is kept at 1 frame every 5 seconds, and a window that opens while idle without a launch event can wait up to 8 seconds to be judged.



## 2026-12-13: Claude Code scopes recent activity by its folder name

`get_recent_activity` takes an optional `cwd`. Only windows whose title or web address contains the last part of that path, ignoring ASCII case, are listed (a path of `/`, `.` or `..` lists everything), so in `~/code/recall` Claude sees the recall repo, its pull requests and its docs, not everything else that was open. The match runs in SQL before the limit, so 20 matching windows come back, not the matches among the latest 20. The MCP instructions ask Claude to pass its working directory. MCP roots are not used: they are deprecated in the 2026-07-28 spec, and this server never sends requests to the client. `get_current_context` and `search` are unchanged for now. The cost: a folder with a common name, such as `app` or `src`, matches unrelated windows, and a project whose pages never show the folder name is not found.

## 2026-12-13: Error lines are found by a few fixed patterns

`ErrorLineDetector` is the first step of the error radar: later, Claude gets the last few errors you saw and what you searched right after. It keeps whole lines that look like `error:` or `Fatal error:` (Swift, Xcode, clang), an exception line such as `ValueError: …` (the last line of a Python traceback, or a JavaScript `TypeError: …`, also after the browser console's `Uncaught` or `Uncaught (in promise)`), `npm ERR!` or `npm error`, and HTTP 4xx and 5xx reasons such as `404 Not Found` in a page title. HTTP reasons are checked in the title only, because pages that explain status codes list them in their text. Stack frames are skipped, because the exception line says what went wrong in far fewer bytes. Warnings are skipped. Each line is cut to 200 characters, repeats are dropped, and `/Users/<name>` becomes `~`, so a path does not give away the account name. The cost: an error worded another way, such as a Rust `error[E0425]` or a Go `panic:`, is missed until a pattern is added for it.

## 2026-12-13: An untouched Mac checks its windows once a minute

The A/B on the M2 Air after the 8-second gap (4ec0299, screen only, battery) measured 1.25% and 1.27% of a core, against 2.44% and 2.24% on 4e0e395. replayd and `LSAuthDispatchQueue`, both from the survey's window list, were still 22 to 46% of busy samples. While nobody touches the Mac, the gap between surveys is now 60 seconds. The periodic survey is not what keeps frames private. A frame is held until a survey clears it, and held frames force a survey on the next 2-second tick. `CaptureGate` drops a frame and asks for a survey at once when a browser window or a title-checked app's window it has not judged is on screen, such as a new private window or a tab whose title changed; other new windows are judged by the survey their held frame forces. A window of an app that was not in the last survey is not captured at all, because the filter lists the apps it includes. The minute survey only refreshes the filter ahead of time. The cost: after a minute idle, the first frame of a new window or tab is dropped and the next one waits for a survey, as it already did between 2-second surveys. A window that was left out and is now allowed again can stay left out for up to a minute if nothing else on screen changes, and the menu's note about what is left out can be up to a minute old.

## 2026-12-13: Time away from the Mac does not count as time on a window

On the user's Mac, `get_digest` listed 81 minutes under "Windows, most time on screen" for a Finder window nobody touched. Nobody was at the Mac for 2 hours, and Recall saved 30 moments for that window: 30 minutes came from the moments' own spans, from first seen to last updated, and 51 minutes from the gaps after them, each counted up to the 5-minute cap. Recall did not record whether anyone was at the Mac. Now the app notes a stretch of time away once there has been no keyboard, mouse or trackpad input for 5 minutes, and when input comes back it saves the stretch in the `away` table, as a start and an end time only: from the last input before it to the input that ended it, as seen by the 5-second housekeeping check. Each moment's counted time, from its start through its span and the gap after it, loses whatever overlaps a stretch away. Stretches are deleted with the moments of the same time range, so "delete the last hour" and retention remove them too. The cost: an absence shorter than 5 minutes still counts. A stretch is saved only when it ends, so a digest asked for during an absence still counts it, and an absence still open when the app quits is not saved. Whether macOS counts time asleep as time without input was not verified, so time asleep may still count. Watching a video, reading or being on a call for 5 minutes or more without touching the Mac also counts as away, from the last input. The new table is a schema change, so the first launch after it makes the usual upgrade backup copy of the database.

## 2026-12-13: The control-file watcher reads the stamp before the state

`RecordingControl.observe` takes the file's stamp first and the state second. In the other order, a write landing between the two reads, such as `recall pause` as the app starts, left the old state remembered under the new stamp, and every later tick skipped the file because its stamp had not changed, so the app kept recording until the next write. Now such a write leaves an old stamp under the new state, and the next tick reads the file again and finds nothing new. The cost: one extra read in that case.

## 2026-12-13: Menu and toolbar lines are found by how often they repeat

Embeddings, snippets and digests spend bytes on menus, toolbars and tab bars that repeat on every screen of an app. `ChromeLines.detect` takes the screen text of one app's recent moments, oldest first, and looks at the last 200. With fewer than 5 it finds nothing. A line, with spaces trimmed, is chrome when it is shorter than 40 characters, not empty, and appears in at least 60% of those texts; a line repeated inside one text counts once for that text. `ChromeLines.strip` drops lines whose trimmed form is chrome and keeps the rest in order. Nothing uses it yet: wiring it into embeddings, snippets and the digest comes later. The cost: a short line truly repeated on 60% of an app's screens, such as a project name in a sidebar, counts as chrome and would be dropped.

## 2026-12-13: Deleting a time range keeps the time away outside it

Deleting moments used to delete every stretch of time away that touched the range, including the part outside it. Deleting the last hour after a long absence then made the earlier, kept moments of that absence count as time on a window again. Now a stretch that crosses an edge of the range is cut at that edge, a stretch that covers the whole range is split in two, and only the part inside the range is deleted. Retention cuts the same way at its cutoff.

## 2026-12-13: `search` takes `cwd` too

`search` takes the same optional `cwd` as `get_recent_activity`, read the same way: the last part of the path, with `/`, `.` and `..` ignored. With it, search returns only screen text from windows whose title or web address contains that folder name, so Claude Code in `~/code/recall` finds the recall repo, its pull requests and its docs, not every page that used the same words. Speech is left out, because a transcript has no window or address to match. Keyword search checks the name in SQL before the limit, with the same ASCII-case-insensitive `instr` as `get_recent_activity`. Meaning search checks it after the nearest neighbors are found, on the 3 times `limit` candidates, because the vector index has no title or address filter. The cost: meaning results for a folder can come back fewer than the limit even when more matching windows exist, and that check ignores case beyond ASCII too, so the two halves of hybrid search can differ on a folder name with accented capitals. A folder with a common name, such as `app` or `src`, still matches unrelated windows.

## 2026-12-13: Error lines get their own tool instead of joining the first note

The ideas list planned to add the last few errors to `get_current_context`. That note is described to Claude as having no screen text, it is the first call in every session, and the "what have I been working on" answer is held to about 600 tokens. Error lines are screen text. So they come from a separate tool, `get_recent_errors`, which Claude calls when the user is debugging. It runs `ErrorLineDetector` over the moments of the last 2 hours, newest first. It keeps each error line once, cut to 80 characters like window titles, and at most 5 lines by default. The text was already redacted when it was saved. The cost: Claude has to decide to call it, so an error is not offered unless the conversation is about debugging. The searches made right after an error are not attached yet.

## 2026-12-13: Leave repeated menu and toolbar lines out of meaning search

The meaning index now embeds each moment without its app's chrome lines, so a vector is about what was on screen and not about "File", "Edit" or a tab bar every screen of that app shares. `EmbeddingIndexer.chromeByApp` reads the newest 200 moments of each app (by bundle ID, or app name when there is none) and runs `ChromeLines.detect` on them oldest first. The indexer keeps each app's result with the time it was found and reuses it for 10 minutes, so a busy app costs one 200-moment read every 10 minutes, not one per 16-moment batch; the moments table has no index on app, and that read scans by time. `EmbeddingText.chunks` takes the chrome set and runs `ChromeLines.strip` before splitting. Meaning search snippets use the same stripping: `SearchService` finds chrome for the distinct apps among the matched moments, keyed the same way, rebuilds each moment's chunks without it and quotes the chunk whose position matched, so the quoted piece is the one that was embedded. If that position is out of range, the snippet is the first chunk instead of empty. Stored text, keyword search, query embeddings and transcripts are unchanged.

Costs:
- Vectors already in the database keep their chrome until the moment is indexed again, for example by a model change or a text change. Nothing forces a re-index.
- Each meaning search that returns screen results does one 200-moment read per distinct app among them, with no cache, since `SearchService` is a struct that keeps no state between searches.
- Chrome found at search time can differ from the chrome used when a moment was indexed, because the app's recent screens have changed since, or the indexer's copy was up to 10 minutes old. A long moment's chunks can then split differently, and the snippet can quote a neighboring piece of the same moment. The result itself is right.
- Chrome changes over time, so the same text can be embedded with a slightly different set of lines left out.

## 2026-12-13: Each error shows the searches made right after it

`get_recent_errors` now puts, under each error line, up to 2 web searches made within 10 minutes after the error was first seen in the asked range, oldest first, as `  then searched "<query>" on <site>`. "First seen" is the oldest moment in the range with that error line, while the line itself still shows the newest time. The searches come from the same source as `get_web_searches`, fetched once for the whole range plus 10 minutes, with repeats kept. Each distinct search address counts once at its first visit, so a query typed again after the error counts when its address differs, as Google's usually does, but not when the exact same address is reopened. Under one error a query is shown once, ignoring case. `errorNote` takes the searches as an argument and stays pure. The cost: a search made in that window about something else is shown too, and an error first seen just before `since` is timed from its first moment inside the range.

## 2026-12-13: Keep masking a secret after its label scrolls off screen

Some redaction rules need two lines: `keyAssignment` finds a value on the line after `api_key:`, and the `sk-`, GitHub, Slack and other key rules follow a key that wraps onto the next line. When the user scrolls so the label, or the first half of a wrapped key, leaves the top of the window, the next capture holds only the value line, which matches no rule on its own, so it was stored raw. `Redactor.secrets(in:)` now returns the raw text each rule masked, with that rule's mask, from the same matching code `redact` uses, so no pattern is copied. After each saved capture, `CapturePipeline` keeps those strings, split into lines and only lines of 8 characters or more, together with the window they came from (bundle ID, title and address). The next capture of the same window replaces each of those strings that appear in its text with the same `[REDACTED:<kind>]` mask, longest first, after the normal redaction. Strings carried this way are kept for one more capture while they stay on screen, so a value that stays visible over several scrolls stays masked. Only the last capture's strings are held, only in memory; they are never logged or written, and `forgetLastSaved()` drops them.

Costs:
- A secret whose label was never on screen in the previous saved capture of that window, for example a window that opened already scrolled past it, or a value seen after the app switched away and back, is still stored raw.
- The raw strings of the last capture live in the process's memory until the next capture replaces them.
- A wrapped key tail shorter than 8 characters is not carried, to avoid masking short common words; that small piece can still be stored.
- Each saved capture runs the rules over its text a second time to list the secrets, and the list is taken from the text as shown, not from its percent-decoded form.
- Any other text on the next screen that is exactly one of those strings is masked too.

## 2026-12-13: Clips left for the next launch are not counted as pending

`recall status` counted every audio segment with no transcript row as pending (issue #66). A clip whose live chunk had sound but no words is left with no row on purpose, so that a later launch tries it once more, and the worker adds it to its skipped set so it is not tried again in the same session. A clip whose audio could not be read or that a pause dropped is skipped the same way. Nothing in the running app would ever take these clips, so the count stayed up until the app restarted. The status line now leaves out the clips this session has skipped and names them separately as "to try again at the next launch", so "clips pending" reaches zero when the queue drains. Which clips are done in the database is unchanged.

## 2026-12-13: Save closed video segments off the recorder actor

`FrameRecorder` used to call `SegmentSaver.save` inside the actor. With `BusyRetry.standard` and the 5 second busy timeout, a locked database could hold the actor for about 30 seconds, so it took no frames, answered no status call and could not stop. Now a closed segment is saved on a private serial `DispatchQueue` owned by the recorder, so the blocking save waits on that queue's thread, not on the actor or a thread of the shared task pool. A small task per segment waits for the one before it, hands the save to the queue and awaits it without blocking a thread, then updates the counts and the last failure on the actor, so segments are saved and counted in order. A segment that closes when its time is up no longer makes `handle` wait for the save. `saveOpenSegments`, and so `stop()` and pausing, wait for every queued save, so nothing is lost at quit, but the actor stays free to answer while they wait. `discardBuffered` waits for every queued save before it returns, as the old inline save did, so "delete last minutes" deletes only after every earlier save has landed and its rows are in range.

Costs:
- `stop()` still returns only when queued saves finish, which can take as long as the database stays busy. Capture stops at once.
- While the database stays busy, each closed segment waiting in the queue keeps its encoded video in memory until its save ends.
- The audio saver (`AudioSegmentSaver`) still saves inside its actor and is unchanged.

## 2026-12-13: The key lock wait gives up after 30 seconds

`ProcessLock.held` used to wait on `flock(LOCK_EX)` with no limit. `RecallDatabase` and `EncryptedFileStore` read the Keychain while they hold `ProcessLock.keyCreation`, so a Keychain read stuck on a password prompt nobody answers made every other Recall program opening a new data folder wait with it, silently. The wait is now a `LOCK_NB` loop that tries every 50 ms until a deadline, 30 seconds by default, and then throws `StorageError.lockWaitTimedOut`, whose message names the lock file and points at a Keychain prompt. The schema lock passes no limit (`.infinity`), because it is held for a whole database upgrade, which can take minutes on a large history, and its waiters already report the upgrade's progress. The cost: a waiter notices a freed lock up to 50 ms later than before, and a key creation that truly takes over 30 seconds, such as a prompt the user answers slowly, fails in the other program instead of finishing there.

## 2026-12-13: Arm the embedding worker's timeout before writing the request

`WorkerProcess.blockingExchange` used to write the request first and set the timeout alarm after. When the write failed because the worker had closed its standard input, `stoppedError` waited for the worker to exit with no alarm set, so a worker that closed its input but kept running (stuck in the model, say) blocked that thread, and every later embed call behind the turn lock, forever. The alarm is now set before the write, so that wait, and a write that blocks on a full pipe, end when the request timeout kills the worker, and the call fails with `timedOut`. The cost: the time spent writing a request now counts toward its timeout.

## 2026-12-13: Comment check parsing rules for YAML quotes, shell arithmetic and block scalars

- In YAML and TOML, a quote only opens a string at the start of a value: at the start of a line or after a space, tab, `[`, `{` or `,`. An apostrophe inside plain text, such as `Don't`, is just a character.
- In shell, `$(( ... ))` and `(( ... ))` are skipped as arithmetic up to the matching close, so `<<` there is a shift, not a heredoc.
- A YAML block scalar (`key: |` or `key: >`) is checked as shell only when its key is `run`. Any other block, such as Markdown in an issue form, is text, and a `#` in it is not a comment.

## 2026-12-13: The server uses RecallKit's search types

RecallServer had its own `SearchMode`, `SearchKind` and `SearchRequest`, copies of RecallKit's, and `ServiceSearch` converted between the two through raw values, falling back to `.keyword` or `.hybrid` when a case was missing. The server now uses RecallKit's types directly and the converter is gone, so a new mode or filter is added once and a missing case fails to build. The cases, raw values and `Codable` encoding were the same in both, so REST and MCP output does not change. The one difference was the default mode of `SearchRequest(query:)`: `.keyword` in the server and `.hybrid` in RecallKit. Every server call site passes a mode, so nothing relied on it. The server keeps its own JSON shape for an answer, `{mode, results, note}` with `SearchResult` entries, renamed from `SearchResponse` to `SearchReply` so it no longer shares a name with RecallKit's `SearchResponse`, which holds `SearchItem` values.

## 2026-12-13: The audio commands no longer take --keychain-service

`recall audio record` and `recall audio export` had a `--keychain-service` option that no other command had, while `RECALL_KEYCHAIN_SERVICE` already changed the service in every Recall program. Someone could test the audio commands with the flag and then run `recall search` or `recall status` without it, which reads the real keys. The flag is gone, so the environment variable is the one way to use throwaway keys, and the README lists it with the other testing variables under "Testing safely". This replaces "The audio commands take --keychain-service" above.

## 2026-12-13: One-time VACUUM for databases made before secure delete

Databases created before `PRAGMA secure_delete` still hold text deleted back then in free pages and in the free space of live pages. `RecallDatabase.scrubFreePagesOnceIfDue()` fixes that once. It creates a `free_pages_scrubbed` table if missing and, when that table has no row, runs `VACUUM`, writes a row with the time, and runs `PRAGMA wal_checkpoint(TRUNCATE)` so the rewritten pages reach the main file and the old tail is cut off. Only the menu bar app calls it, from housekeeping next to retention, once per launch and off the main thread, so `recall` CLI and MCP opens never pay for it or wait on it. It throws, and the app logs the error like the other housekeeping steps. `VACUUM` cannot run inside a transaction, so this is not a migration step (migrations each run in `BEGIN IMMEDIATE`), and the flag is a table rather than a `user_version` bump so the upgrade path does not make one more full backup copy, which would hold the same deleted text for 7 days. A brand-new database (stored version 0) was written with secure delete from the start, so `connect` writes the row right after the migrations and it never runs `VACUUM`. SQLCipher runs `VACUUM` in place with the same key.

`VACUUM` can need free disk space up to twice the size of the database (a temporary copy plus the WAL), so the function first checks that the disk has at least twice `page_count × page_size` free. If not, it writes no row, returns `notEnoughSpace` and the app logs it; the next launch tries again.

Costs:
- If another process holds the write lock past the 5 second busy timeout, the error is logged, no row is written, and the next launch tries again.
- While `VACUUM` runs it holds the database lock, so on a large database recording writes wait for the full rewrite once.
- A crash after `VACUUM` and before the row is written means one more `VACUUM` on the next launch.
- If another program is reading the database during the checkpoint, the result says busy and the app logs `checkpointBusy: true`. The row is still written; the old pages stay in the WAL and in the file's old tail until a later checkpoint, which SQLite runs on its own as writes continue.
- The app only tries once per launch, so a database reopened in the same launch (for example after Retry) waits for the next launch.

## 2026-12-13: Test fakes move to RecallTestSupport and dead shims go

Issue #80 listed code in the app's modules that only tests used, or nothing used. `HashingEmbeddingEngine` and `KeywordSearch` are test fakes, so they move unchanged to a new library target, `RecallTestSupport`, under `Tests/`, which only the test targets depend on; they no longer ship inside Recall.app. `FrameRecorder.purgeVideo(olderThan:)` had no caller, since `RetentionJob` and the tests call `VideoRetention` directly, so it is deleted. The `MomentStore.open(in:)`, `openExisting(in:)` and `fileName` shims over `RecallDatabase` are deleted: `CapturePipeline.live` opens a `RecallDatabase` with the Keychain key store and the default silent upgrade, as the shim did, and the tests open `RecallDatabase` directly. `chooseEngineTier` and `SearchResultFormatter` were already gone on main.

## 2026-12-13: LiveCapture.swift is split by what it holds

Issue #81 noted that `LiveCapture.swift` held `CapturePipeline.live` and `CaptureContext.live` under a name that said neither. The file is split into `CapturePipeline+Live.swift` and `CaptureContext+Live.swift`, the usual `Type+Topic` naming. The code moves verbatim, so behaviour does not change. `CaptureContext.live` is the larger part, so it takes the old file's history through `git mv`. Both files keep the full original import list, so neither loses a module it needed. The `CaptureSource` rename in the same issue touches many files that other open pull requests also change, so it is left for a later change.

## 2026-12-13: The search page gets a read-only token

`POST /v1/ui/session` used to hand the page the server's full token, which can also change the recording switches through `POST /v1/control`. The page only reads, so a script that ever ran in the page would have had more power than the page needs. Now `HTTPServer.start` makes a random secret per server run, and the page token is the hex HMAC-SHA256 of the current server token under that secret. The session trade hands out that value, and `RequestGuard` works it out again from the token file on each request. `RequestGuard` accepts it only for `GET` requests; any other method (`POST /v1/control`, `POST /mcp`, `POST /v1/ui/ticket`) gets 403 `read_only_token`. The server token keeps working everywhere. The rule is by method rather than a route list because every route that changes something, or that hands out more access, is a `POST`, and a new `GET` route has to be read-only anyway.

Deriving the page token from the server token means `recall server rotate-token` still cuts off an open search page at once: the old page token no longer matches and gets 401, so the page's "It may have been rotated" message stays true. Restarting the server (or the app) also ends every page token, because the secret is new.

## 2026-12-13: Reuse the last screen text while the Mac is untouched and the window is the same

Mac profiles of an idle Mac (`idle-cpu-d5da9e1`) put about 14% of busy samples in `TextWalker` Accessibility reads (`AXElementNode.nodes` and `readString` under `TextWalker.visit`). PR 298 cut the read rate to every 10 seconds once input has been idle for 30 seconds, but each of those reads still walked the whole front window, even with no input and the same window in front. `AccessibilityReader` now asks `IdleTextReuse` for the text. It reuses the text of the last walk, without walking, only when all of these hold: the window is the same (bundle ID, title, URL, process and frame), input has been idle for at least `UserInput.restAfter`, there has been no input since that walk, and the walk is less than 60 seconds old. Otherwise it walks as before. It always walks when the window's place (process and frame) is unknown, so two windows of one app with the same title can never share text; the place already carries the process ID, so nothing more is added to the key. It never keeps a walk whose text is empty, since an empty result is often a web view's partial first walk, or a walk that `TextWalker` stopped early at its node or time limit (`walkText` reports this; the character limit is a full read and is kept). So a page too big to walk within the limits is walked on every read, as before. A clock that goes backwards also walks. The focused window, title, URL and exclusion checks still run on every read, so a new window or an excluded page is seen at once; only the text walk is skipped. No new text is read, so nothing new is recorded, and the video side and its rule that frames are held until a clearing survey are untouched. `CapturePipeline.forgetLastSaved` also clears the reused text through `ScreenSnapshotProvider.forgetLastRead`, so discarded text is not kept in memory. The cost: text that changes on its own while the Mac is untouched, such as a new chat message, is recorded up to 60 seconds later instead of up to 10.

## 2026-12-13: Reject a wrong-length key before opening, and name SQLCipher key failures

Issue #89 saw one test fail with SQLCipher's "PRAGMA key requires a key of one or more characters". That text is SQLCipher's catch-all for any non-OK result from `sqlite3_key_v2` (see `pragma.c` in SQLCipher), not proof of an empty key: `Database` already refused any key that was not 32 bytes before running `PRAGMA key`, both on main and at the failing commit, so Recall always sends 64 hex digits. The test keys come from a fresh `InMemoryKeyStore` per test and a per-test UUID temp folder, so no shared key state was found that parallel tests could race on. The real cause is not known.

Two small changes make the next failure easier to read:
- `Database.init` checks the key length before `sqlite3_open_v2`, so an empty or short key never reaches SQLCipher at all and no file is created. `StorageError.badKeyLength(0)` now says the key is empty.
- A failure of `PRAGMA key` itself is thrown as `StorageError.keyNotAccepted(code:message:)`, which adds that the key had the right length and the failure is inside SQLCipher, and keeps SQLCipher's own text. The code is always 1 (SQLCipher reports any `sqlite3_key_v2` failure as a parse error), so it does not tell the causes apart; calling `sqlite3_key_v2` directly would, but it is hidden behind `SQLITE_HAS_CODEC`.

## 2026-12-13: A worker that refuses input is killed at once

When writing a request to the embedding worker fails and the worker is still running, it can no longer take work, so Recall kills it before waiting for it to exit and reports a timeout. Before, it relied on the request alarm to kill a worker that closed its input but kept running. On a busy machine that alarm, which runs on a shared dispatch queue, fired up to 30 seconds late (seen on CI for PR 362). The alarm itself now runs on its own serial queue: a queue made with a label can start a new thread when the shared pool is busy, while `DispatchQueue.global()` waits for a free one, so a hung read is likely also killed on time. A worker that has already exited is not killed and is reported by its exit status, as before. The stuck-worker test no longer checks wall-clock time: on a CI runner with 1,600 tests in parallel even launching the fake worker took up to 28 s, while the error alone tells the fix apart (without it the call ends with the worker's exit status after its 30 s sleep). Cost: a worker that exits in the instant between the failed write and the check is reported as a timeout instead.

## 2026-12-13: Status-only types follow their own small protocol

Issue #81 asked either for a name for `CaptureSource` that fits the server and the indexer, or for a separate protocol so status-only types stop implementing empty lifecycle methods. The separate protocol touches 4 source files; the rename touches every conforming type and test fake, about 20 files that other open pull requests also change. So `StatusSource` (RecallCore) now holds `name`, `statusLine()` and `statusDetails()`, and `CaptureSource` refines it with `start`, `stop`, `apply` and `discardBuffered()`. `TranscriptionStatusSource` follows only `StatusSource`. `LiveSources` takes `[any StatusSource]`, writes status lines for every entry in the given order, and runs the lifecycle only for the entries that are a `CaptureSource`, so the menu and `recall status` show the same lines in the same order as before. `LiveSources.sources` no longer lists the transcription line, so the app's "started N sources" log counts one fewer. `CaptureSource` keeps its name, even though `LocalServer` and `EmbeddingIndexer` capture nothing.

## 2026-12-13: Shared temp folder helper and login item fake

Issue #83 listed helpers and fakes that test files copied. `RecallTestSupport` now holds one `temporaryFolder(_:)` and one `FakeLoginItemService`. The private `tempFolder()` copies in `LiveSourcesTests`, `BufferDiscardTests` and `RecordingControlTests`, and the `temporaryFolder()` copies in `ModelFolderTests` and `MCPActivityTests`, all returned a new path under the temporary folder without creating it, so they now call the shared one; they lose their per-file name prefix, which only helped someone reading `/tmp` by hand. `MenuBarControlTests` keeps its own, because it also creates the folder and throws, and `RecallCLITests` does not depend on `RecallTestSupport`. The onboarding tests' `StubLoginItemService` always said disabled and did nothing; the RecallKit tests' fake starts disabled and only changes when `setEnabled` is called, which the onboarding tests never do, so both use the fake and `RecallAppTests` now depends on `RecallTestSupport`. The transcription engine fakes stay where they are: `HalfSecondEngine` always returns one half-second "chunk", `FakeEngine` returns nothing for no samples and one second of "hello" otherwise, and `ScriptedEngine` and `GatedEngine` are actors with call counts and a gate, so no two behave the same and merging them would change what the tests check.

## 2026-12-13: The sleep check marks setup done in its own data folder

`scripts/verify-sleep-cycle.sh` starts the app on a fresh throwaway data folder. A data folder without `onboarding.json` counts as a first launch, so the app paused recording and showed the welcome window, and every later check that expects `recording` failed. Before it starts the app, the script now writes `onboarding.json` in that throwaway folder with all three permissions listed as skipped, the same file the welcome window writes when you finish it, so the app neither pauses nor shows the window. It then runs `recall resume`, which reads `RECALL_DATA_DIR`, so `control.json` in that folder says not paused. The script already refuses to run on Recall's own data folders, so the real one is never touched. Listing every permission as skipped means the window stays closed even on a Mac that has not granted them; checks that need a permission still fail on their own.

## 2026-12-13: The session-start note says it is get_current_context's result, and when

The Mac check of the session-start hook (RECAL-34) found Claude still called `get_current_context` once when asked "what have I been working on?", even though the hook note is that tool's output. The note's first line ended with "Recall's MCP tools give more detail if a question needs it", and both the MCP instructions and the tool's description said to call `get_current_context` first, so Claude did. The hook also runs after `/clear` and compaction, and a resumed session keeps an old note, so "don't call it" alone would leave Claude reading a stale note. The header now names the time it was made, in the same `HH:mm` and time zone form the note's own lines use (`DayRecap.clockFormatter`, reached through `RecallQueries.clockTime`), and says the note is `get_current_context`'s result at that time: skip the call while the note is recent, call it again if time has passed or the user asks what they are doing now, and use Recall's other tools for older days or specifics. The MCP instructions and the tool's description say the same. The hook passes one `now` to both the header and the note so their times match.

Size: the header was 174 bytes and is now 278 bytes in `Europe/London`, about 104 bytes more, and at most about 297 bytes with the longest time zone name. The note under it is still capped at `currentByteLimit`, 1,300 bytes, and a status warning line of at most about 80 bytes can come above the note. So the whole hook output is at most about 1,680 bytes, and about 1,580 bytes when there is no warning. The M1 target is 600 tokens for one `get_current_context` answer, not 600 bytes; the 1,300-byte note is about 565 tokens at the 2.3 bytes a token measured on the Mac, and the header's plain English adds roughly 60 to 70 tokens, so a hook output at the cap can pass 600 tokens. Whether Claude now makes 0 calls needs the Mac re-run.

## 2026-12-13: The SessionStart hook follows CLAUDE_CONFIG_DIR

`recall connect` registers the MCP server by running `claude mcp add`, and `claude` itself reads `CLAUDE_CONFIG_DIR`, so that entry already landed in the right config folder. The hook was written by Recall directly to `~/.claude/settings.json`, so with `CLAUDE_CONFIG_DIR` set Claude Code never saw it. `ClaudeSetup.settingsFile(home:environment:)` now uses `CLAUDE_CONFIG_DIR` when it is set and not empty, as Claude Code does, and falls back to `~/.claude`. The environment is a parameter so tests do not depend on the machine's own variables. Recall has no command that removes the hook or the Claude Code MCP entry (`uninstall.sh` and the AI apps window do not touch Claude Code), so there was no removal path to bring in line.

## 2026-12-13: The session-start note answers only the first message

The note's header used to tell Claude to skip `get_current_context` while the note was recent. A Mac run showed that Claude has no clock to judge "recent": in an open session with a 6-minute-old note, "what have I been working on?" made no call and missed the 2 newest items, in 2 of 2 runs. The header now says to use the note only for the user's first message and to call `get_current_context` for later questions, a rule Claude can follow without knowing the time. New sessions keep the 0-call first answer, which used about 31–34k tokens against about 101k without the hook. The MCP instructions and the tool description say the same. The header is 262 bytes in `Europe/London`, shorter than before.

## 2026-12-13: The pause hotkey pauses for an hour

On a real Mac one press of the pause shortcut (Control-Option-Command-R) stopped recording for more than 3 hours overnight, and nothing reminded the user. The shortcut now does what "Pause for" > "1 hour" does: it pauses with a saved end time and recording resumes on its own after 60 minutes through the existing timed-pause path (`pausedUntil`, `resumeIfTimedPauseEnded`). Pressing it while paused, timed or not, still resumes at once. Auto-resume was chosen over a reminder notification because it needs no notification permission and works even if the user never looks at the screen. The menu's "Pause recording" and `recall pause` stay open-ended, for a deliberate long pause. The menu now shows the shortcut next to "1 hour" instead of "Pause recording", and still next to "Resume recording".

## 2026-12-13: The context note says pages were opened

On a real Mac, Claude's answers built from the `get_current_context` note sometimes said the user searched for pages they had only opened. The note's heading said only "Last 30 minutes, newest first", so nothing told Claude that a line like "Safari: Budget sheet (example.com)" is a page that was open and only lines that start with "searched" are searches. The heading now reads "Last 30 minutes of windows and pages opened and searches made, newest first, ...". It adds 46 bytes to a note capped at 1,300, which can drop one older line when the note is full. The lines themselves are unchanged.

## 2026-12-13: Start SQLCipher once before any database opens

Issue #89's error, "PRAGMA key requires a key of one or more characters", is SQLCipher's text for any failure of `sqlite3_key_v2`, and `Database` only ever sends a 32-byte key, so the key was not empty. Reading SQLCipher 4.20.0 (the version in `Package.resolved`, also at the failing commit) shows how a good key can still fail. `sqlite3_initialize` in `main.c` sets `isInit = 1` and lets go of its init mutex first, and only then runs `SQLITE_EXTRA_INIT`, which for SQLCipher is `sqlcipher_extra_init`; that is what sets `sqlcipher_init = 1` (`sqlcipher.c`). Any other thread that calls `sqlite3_open_v2` in between sees `isInit` and skips the wait, opens its file, and reaches `sqlcipherCodecAttach`, which returns `sqlcipher_init_error` (`SQLITE_ERROR`) while `sqlcipher_init` is still 0. `pragma.c` turns that into the message above. The window is short and only exists at the first open in a process, which fits one failure in seven full test runs: Swift Testing starts hundreds of tests at once, and many open a database first thing. The other ways `sqlcipherCodecAttach` can fail are out of memory, no key, or no open btree, none of which fit.

`Database` now calls `sqlite3_initialize()` once through a `static let` before its first `sqlite3_open_v2`. Swift runs a `static let` once and makes every other thread wait until it is done, and that one call runs `sqlcipher_extra_init` to the end before it returns, so no open can start while SQLCipher is half started. A start failure is thrown as `StorageError.sqlite` with "SQLCipher did not start". Every SQLCipher connection in Recall goes through `Database.init`, so nothing else needs the call. The new process test starts 8 fresh helper processes that each open 16 databases on 16 threads at once, the case that could hit the window; it can pass by luck without the fix, so it guards the fix rather than proving the cause.

## 2026-12-13: Idle text reuse never reuses a cut-off walk

`IdleTextReuse` reused the last accessibility text walk while the user was idle, unless the walk had stopped early. But `TextWalker` only set `stoppedEarly` for the node limit and the time limit. The character limit and the depth limit also cut text, without saying so, so a cut-off walk could be reused for up to 60 seconds and anything past the cut stayed unsearchable that long. Both limits now set `stoppedEarly`, so a cut-off walk is never reused and the next read walks again. A walk that fills exactly to the character limit also counts as cut off, because the walk stops there and any text after it is unseen. Browser walks already treated both limits as incomplete, so they do not change.

The longest reuse (`IdleTextReuse.longestReuse`) drops from 60 to 10 seconds. RECAL-44 showed an edit made 14 seconds into an idle stretch only became searchable at 68 seconds, because a page can change with no keyboard or mouse input (a reply arrives, a page updates itself). With 10 seconds, an idle window is walked again at least every 10 seconds, so such a change shows up within about 10 seconds plus one capture.

The cost: when nothing changes, the capture loop already waits `ScreenTextSource.restingInterval` (10 s) between idle captures, so a 10 s reuse limit means steady idle captures nearly always walk again. Reuse now mostly covers captures that follow soon after a walk, such as the 2 s captures after a change. Idle walks go from about one a minute to about one every 10 s, so idle CPU must be measured on the test Air before and after this change.

## 2026-12-13: The microphone hands over audio in 100 ms batches

Idle CPU with the microphone and screen on was 1.22–1.39% against 0.6% with the screen alone, and the target is under 1%. In a silent room most of the microphone's cost is thread wakeups: every tap callback converted its buffer to 16 kHz and called `onSamples`, which yields into the recorder's `AsyncStream` and wakes the `StreamRecorder` actor once per buffer. `MicrophoneInput` now passes each converted piece to `AudioSampleBatcher`, which joins pieces under a lock and calls `onSamples` once it holds at least 1,600 samples (100 ms at 16 kHz). Only `MicrophoneInput` changed; `StreamRecorder`, `AudioChunker` and the gate counts are untouched.

A batch keeps the first piece's `startedAt` and `heardAt`. The chunker and `heardUntil` work out the end from the sample count, so a batch covers the same range as its pieces back to back. If a piece does not start within 100 ms of where the batch ends, measured on the monotonic `heardAt` clock, the batch is handed over first and the piece starts a new one, so a gap is never folded into a batch. Stopping, a restart and an audio device change hand over whatever is left before `onStop` runs; a tap callback that arrives after that is handed over at once, as before. `discardHeld()` drops what the batcher holds, which the recorder would drop anyway because it all came before `discardedUntil`, so audio heard after a discard never shares a batch with audio from before it. A batch is checked against preview playback as one piece, so a batch that touches a preview range is dropped whole: up to about 100 ms more than before at a preview's edges.

The IO buffer is already asked for 4,096 frames, about 85 ms at 48 kHz, which is about 1,365 samples at 16 kHz. If the device honours that, two buffers make one batch and the wakeups halve; if it delivers smaller buffers, the saving is larger. The first tap buffer's `frameLength` and sample rate are now logged once at start (`mic tap N frames, R Hz` in the audio log category) so the real buffer size is known. Air test: on a verification build, with the mic and screen on in a silent room for 30 minutes, read the `mic tap` log line, then compare average idle CPU with the 1.22–1.39% baseline and the 0.6% screen-only figure; also re-run the 30-minute synthetic workday and the mic sample balance check to confirm every expected event and no lost samples.

A batch holds at least 1,600 samples plus up to one more tap buffer, so with the 4,096-frame buffer it is about two buffers (about 170 ms). That is how much more audio can be dropped whole at a preview edge, a discard, or a screen lock or unlock, because the away check and the preview check now apply to each batch rather than each buffer.

## 2026-12-13: Drive offload needs exactly one valid copy

Plane RECAL-57: offloading to Google Drive could delete the only copy of a recording. `MediaArchiver.archive` kept the first Drive row with a file's name, so with two rows of the same name (in one listing page or across pages) it trusted one of them and `offload` deleted the local file, while `MediaRestorer.restore` refused both rows as `severalOnDrive`, leaving nothing that could be restored. Rows with an empty ID, and uploads that came back with an empty ID or another name, were also trusted.

There is now one rule, `DriveFile.onlyCopy(of:in:)`, used by archive, offload and restore: Drive must list exactly one row with the file's exact name, and that row must have a non-empty ID, a size above zero and an MD5 checksum. Archive groups the full listing (every page) by name and applies the rule to an existing copy, and also to the row an upload returns. Right before deleting anything, `offload` lists Drive again and applies the rule plus a size and MD5 check against the local file; if the listing fails or any check fails, the local file stays and the reason goes into `ArchiveReport.errors`, which the existing summary log already shows. Restore applies the same rule, so a row with no ID, size or checksum now fails with `RestoreError.incompleteOnDrive` before a download is tried. Nothing is deleted from Drive to fix duplicates: that needs a person to choose, and keeping the local file is always safe.

The second listing costs one more Drive request per offload run that has files to remove, and the MD5 of each file is read again at that point. Both are small next to the upload, and they close the window where another Mac uploads the same name between the first listing and the delete.
