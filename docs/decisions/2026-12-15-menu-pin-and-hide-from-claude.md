# Put Pin and Hide from Claude in the menu bar menu

Rank 35 in the feature ideas says two built features are hard to find. Pin a window had only a hot key, and hiding an app from Claude lived only in `config.json`, which `recall config show` did not print. This change adds two menu items and two summary lines (RECAL-143).

## What we chose

- "Pin this window" sits next to "Copy context for Claude" and runs the existing `MenuAction.pinFrontWindow`, the same action as the hot key. It shows the pin hot key, which `registerHotKeys` now stores in `MenuState.pinHotKey` like the search and context keys. It is greyed out until the database is open, because pinning needs it.
- "Hide <app> from Claude" sits between Pin and "Connect to Claude Code…". The menu reads the front app from `NSWorkspace.frontmostApplication` when it opens. Opening a menu bar menu does not activate Recall, so this is the app the person was using. The item is left out when there is no front app or the front app is Recall itself.
- `ConfigFile.hideAppFromClaude` adds the bundle ID to `claudeHiddenBundleIDs` the same way `setServerEnabled` writes `server.enabled`: under the config lock, after loading the file so a broken file is an error, and keeping every other field. It does nothing when the app is already hidden, compared without case as `ShareFilter` does.
- An alert says what changed, or that the app was already hidden. New Claude sessions read the list when they open the database, so they leave the app out at once. Claude sessions already open, the local server and Copy context for Claude (filtered once pull request 570 lands) keep the list they loaded, so the alert says to reopen Recall and restart those sessions.
- `ConfigSummary` prints two lines, apps and sites hidden from Claude, with "none" when a list is empty.

## What it costs

- There is no undo in the menu. To show an app to Claude again, edit `claudeHiddenBundleIDs` in `config.json`.
- The menu does not check whether the front app is already hidden, so the item still shows for it. Choosing it again changes nothing.
- Recall's menu is being simplified in RECAL-69 (open pull requests 503, 420, 316 and 253 touch `MenuModel.swift`). These items are small so they move easily with that work.

## Where to look

- `Sources/RecallApp/MenuModel.swift`, `Sources/RecallApp/StatusItemController.swift` and `Sources/RecallApp/AppDelegate+ClaudeHidden.swift`
- `Sources/RecallKit/ConfigFile.swift` and `Sources/RecallKit/ConfigSummary.swift`
- `Tests/RecallAppTests/MenuModelTests.swift` and `Tests/RecallKitTests/ConfigFileTests.swift`
