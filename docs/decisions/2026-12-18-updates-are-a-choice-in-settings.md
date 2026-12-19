# Make updates a visible choice in Settings

A first-time user should be able to find Check for Updates and decide whether Recall installs updates by itself. Recall must not decide for them, and a build that cannot update must not show controls that do nothing.

## Decision

Settings › General shows the running version, a line that says what Recall does now, and one choice with three options: Don’t Check Automatically, Check Daily and Ask Before Installing, and Install Updates Automatically. Nothing is selected until the user picks one. Automatic updates stay off and Recall does not check on its own before then. Settings says so and invites the choice. Recall shows no popup and Sparkle shows no permission prompt. Until a choice is made, the Recall menu shows Choose How Recall Updates…, which opens Settings › General. The Recall menu offers Check for Updates… next to Settings…. When an update has been downloaded, or Install and Relaunch was postponed, both places offer Restart to Update with a line that says what the restart is waiting for, such as call mode or a moment being saved. With Check Daily and Ask Before Installing, a new version appears in the menu as Recall X Is Available….

The choice is stored by the updater, not in `config.json`, so it carries across updates. Only a click changes it.

When the build has no signed update feed, or runs as a verification build, from outside an app bundle or under tests, Settings shows one line explaining why and no update controls, and the menu item is absent. If the build does not allow automatic installs, that option is hidden. Sparkle reports an earlier automatic choice as a request to ask first in that build.

Existing trial and local update items stay where they are. The public update controls are added after them.

The rules are in `SettingsSection.appUpdateEntries` and `MenuModel.entries`, the choice control in `SettingsWindow.swift`, and the checks in `Tests/RecallAppTests/AppUpdateSettingsTests.swift`.

## Tradeoffs

- Check for Updates… is unavailable while the screen is locked or the Mac is asleep, matching Settings….
- Installing automatically restarts Recall only. Other apps stay open. Open text connections can keep using the previous version. Pair again to share screen images.
- Builds that cannot update get no menu item, invitation or prompt. Settings shows only the reason.
- The choice lives in the updater’s own preferences. Deleting Recall’s data folder does not reset it.
