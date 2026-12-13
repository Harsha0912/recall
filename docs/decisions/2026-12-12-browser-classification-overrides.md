# Configured browser classification

Issue 193. Bundle detection can mistake Gecko applications and HTTP handlers for browsers, while Electron browsers need an explicit way to enable address checks.

`alwaysBrowserBundleIDs` and `neverBrowserBundleIDs` in config.json override both built-in browser names and bundle inspection. Matches are exact and case insensitive. Always wins on a conflict because treating an uncertain app as a browser preserves address checks. Tor Browser and Mullvad Browser cannot be made ordinary apps by either list. Their existing private-window policy still applies, including the separate recordPrivateWindows setting.

Each live capture path gets its own immutable configured BrowserDetection instance. The classification flows into Accessibility text capture, video surveys, front-window checks, browser window events and system audio privacy surveys. The shared default detector has no configurable state. App exclusions and private-title checks remain separate from classification.

A never-browser override deliberately removes address and blocked-site checks for the named app. This is intended for applications that are not browsers. An always-browser override fails closed when an address cannot be read; an Electron browser whose sound processes cannot be mapped silences system audio while its privacy is in doubt.

`recall status` lists running apps treated as browsers only because of bundle detection, with their name and bundle ID. It omits explicitly configured and built-in browsers. Settings changes require restarting Recall, as with other capture configuration.

Tests use fake bundles, windows, address reads and config JSON. No real browser or recording run was performed for this change.
