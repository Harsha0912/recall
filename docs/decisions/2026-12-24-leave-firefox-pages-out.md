# Leave pages out of every browser built on Firefox

Recall doesn't support Firefox yet, and the README says that its text and video are left out. Recall now decides that by the browser.

- **What stays out:** page text, address and title of Firefox and of browsers that use its engine, such as Tor Browser, Mullvad Browser, LibreWolf, Waterfox and Zen, and their windows in pictures and video.
- **How Recall knows them:** by app ID in `GeckoBrowser.bundleIDs`, or by the engine's file inside the app. The answer is remembered while the app runs, so an update in between doesn't change it. The ID of Floorp isn't confirmed. Its engine file is enough.
- **Not a browser:** Thunderbird is read like other apps. So is an app that keeps its own files in `Resources/app`, as Zotero does. Any other app with this engine counts as a browser until it's named in `neverBrowserBundleIDs`. For text and video, that setting has no effect on the IDs on the list. This changes `2026-12-12-browser-classification-overrides.md`.
- **Cost:** some pages of Firefox, and of other apps that count as browsers because of this engine, were saved before and no longer are. That includes video kept with **Keep Browser Video Without an Address**, and Tor Browser and Mullvad Browser with `recordPrivateWindows` on. What is already saved stays.
- **Sound is not part of this.** Its rules stay as they were, so sound from Firefox can still be recorded. `GeckoSoundTests` checks the decision for made-up windows.
- **Unchanged:** Safari, Chrome and the other browsers.

`BrowserDetection.screenKind` treats these apps as browsers, and `BrowserURLReader.walk(in:)` refuses their pages. Read `GeckoBrowserTests` with it.
