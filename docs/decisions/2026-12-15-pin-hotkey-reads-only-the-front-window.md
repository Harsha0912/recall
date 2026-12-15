# Pin the front window with ctrl+opt+cmd+P and skip windows capture would not record

This is the second step of "pins / remember this" (RECAL-119). It adds a fifth shortcut, `hotKeys.pin`, that saves a pin for the window in front.

## What we chose

- The default is `ctrl+opt+cmd+P`, next to the other four on ctrl+opt+cmd. Like them, `""` turns it off and another combo moves it.
- `AccessibilityReader.frontWindow()` reads the same app name, window title and browser detection that capture uses for moments, through the shared `focusedWindow(of:)`. For a browser it reads the address with `BrowserURLReader`, as capture does. It never walks the page for text, so a pin holds no screen text.
- `FrontWindowPin.pin(for:exclusions:)` turns that read into a `Pin`, or nothing. It asks `ScreenPrivacy.reason`, the same check `CapturePipeline` uses, so a blocked app, a blocked site, a private window, and a browser page whose address could not be read get no pin. A pin would otherwise keep a title that capture deliberately left out. The title and address go through `Redactor.redactURL`, as a moment's do, so a card number or token in them is masked.
- The status item flashes after a pin is saved, as it does after the context shortcut copies. Nothing else is shown.
- Pinning still works while recording is paused, because the user pressed the key on purpose.

## What it costs

- Someone who already set another shortcut to `ctrl+opt+cmd+P` now gets the "two shortcuts are the same" error naming `hotKeys.pin` when Recall starts. They set `hotKeys.pin` to `""` or another combo. `MediaSettingsTests` used that combo for pause, so it now uses `ctrl+opt+cmd+J`.
- A skipped window gives no feedback, so the user cannot tell "blocked" from "key not pressed". The log says "skipped".

## Where to look

- `Sources/RecallCore/HotKeySettings.swift` and `Sources/RecallApp/AppDelegate+Actions.swift`
- `Sources/RecallApp/AppDelegate+Pin.swift`, `Sources/RecallKit/FrontWindowPin.swift` and `frontWindow()` in `Sources/RecallScreen/AccessibilityReader.swift`
- Tests: `Tests/RecallCoreTests/HotKeyTests.swift` and `Tests/RecallKitTests/FrontWindowPinTests.swift`
