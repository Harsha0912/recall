# Show only the browser windows Recall has checked

A browser opens many small windows, such as address suggestions, tooltips and menus. Recall's screen filter names the browser as an app, so each new window is in the picture at once and the filter has to change to hide it. A change can take seconds, and pictures are refused until it's done.

With the new way, the filter doesn't name browsers as apps. It names each browser window Recall has checked and allowed. A new window isn't in the picture until it's checked, so nothing has to be hidden.

**It's off.** There's no setting for it. It's on only when `visualTrial.checkedBrowserWindows` is `true` in `control.json`. Any other value means off, and then the filters, the changes and the refusals are the same as before. `FilterBehaviourRecordTests` compares them with a record made from the code before this change.

## When the new way is used

All of this must be true. Otherwise the whole filter is built as before. The two ways are never mixed in one filter.

- The switch is on.
- macOS is 14.2 or later.
- No capture trial is on.
- A browser is running.
- No app that the filter lists has a window that's left out.

The last rule is there because the new way needs `includeChildWindows = false`, so sheets and menus attached to a checked window stay out. That setting applies to everything in the picture. With it off, a sheet of another app's hidden window could show.

## Changing from one way to the other

`includeChildWindows` belongs to the stream, not to the filter. macOS changes the two in separate steps, and between the steps something could show that shouldn't. So a stream keeps the way it started with:

- If a stream that uses the new way can no longer use it, the gate closes at once. If that's still so after three checks, about two seconds, the streams start again the old way.
- If the old way is in use and the new one has been possible for a minute, the streams start again. If that didn't help, or didn't last, the wait doubles each time, up to 30 minutes.

Starting again takes a few seconds without pictures, like a display change.

## What the gate judges

- **It judges what the filter in use can show,** for each display. While a change is running, and after one that failed, it counts both the old and the new filter, because macOS may be using either.
- A browser window that none of them can show doesn't block a picture, hold pictures back or count as the front window.
- A window they can show is judged as before, title included. If it isn't allowed now, the picture is refused. That covers a window number that another app has taken over.
- When a tab starts or stops playing sound, Chrome, Edge and Brave change the window's listed title. That counts like any other title change: the picture is refused and Recall checks the window at once. If its page is still allowed, the window stays named and the filter doesn't change. The check itself still sees past the mark, as in [a tab with sound keeps its window](2026-12-22-a-tab-with-sound-keeps-its-window.md).
- For two seconds after a window was added, a late picture may still lack it. Until then Recall checks that window as if it's in the picture, but never uses the picture to read its text.
- If macOS returns no window list, no picture is allowed.

## When the filter changes

- A checked window that goes to an excluded site, turns private or loses its title is refused at once. The gate stays closed until the filter has changed, and then pictures from the next two seconds are dropped.
- A checked window that's minimized, hidden or on another Space can't be checked, so it's taken out. It comes back after the next check that sees it. That's as before.
- A checked window that closed needs no change if macOS returned a window list and its browser is still running. If the browser is missing from the list, or the list is empty, the gate closes and the window is taken out.
- After a failed change, the next one is always sent, and the gate stays closed if the failed one had to hide something.

## Costs and limits

- A new browser window is missing from pictures until it's checked and the filter has changed. New tabs aren't affected.
- In full screen, a browser may show its toolbar in a separate window. That window has no address, so it stays out.
- One app with a window that Recall can't read keeps the old way in use for as long as that window is open.
- A picture with nothing in it can be kept a little more often than the old way. After a filter change, the check for such pictures allows for late ones for 0.1 seconds, the gate for 2 seconds.
- How macOS treats these filters was tested on macOS 26.6 with made-up windows, not on macOS 27 or with real browsers.

Read `FilterContents.swift`, `FilterSync.swift`, `CaptureGate.swift` and `FilterWay.swift`. The tests are in `CheckedWindowFilterTests`, `CheckedWindowRandomTests`, `CheckedWindowPlanTests`, `CheckedWindowSoundTests` and `FilterWayTests`.
