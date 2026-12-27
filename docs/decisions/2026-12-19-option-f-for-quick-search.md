# Open Quick Search with Option-F by default

RC3 shortens the global shortcut from four keys to two. This updates “2026-12-12: A shortcut opens the search page from any app” in `DECISIONS.md`. Option-F can take over a keystroke in another app. Use Settings → Advanced to change or clear it as described in [the shortcut picker decision](2026-12-19-quick-search-shortcut-recorder.md).

When another Recall action uses Option-F and the config omits `hotKeys.search`, keep Control-Option-Command-F for Search so existing configs still load. Explicit shortcuts and empty strings keep their meaning. See `HotKeySettings.swift` and `HotKeyTests.swift`.
