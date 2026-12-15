# Read the window title again after reading the page

`get_recent_activity` showed a Google Search window title next to a support.claude.com address. `AccessibilityReader` read the window title first, then walked the window for the address and the text, which can take up to about 200 ms. When the user follows a link, the browser changes the web area's address as soon as the new page starts to load, but the window keeps the old page's title until the new one arrives. One read could then pair the old title with the new address and the new page's text, and that row stayed in the history.

## What we chose

`AccessibilityReader.readWithSteadyTitle` reads the title again after the page read. If it is the same, the snapshot is kept. If it changed, the whole read runs once more with the new title. If the title changes again, or cannot be read, the reader saves nothing for that tick and forgets its reused text, so the capture loop reports "nothing on screen" and tries again on the next tick.

Retrying with the new title also runs the private window and excluded title checks on the title the page really has, so a page whose title turns private during the read is kept out.

## Why not drop only the address

Saving the snapshot without the address would still pair the old title with the new page's text, and it would hide where the user was. Skipping one tick during a page load loses little, because the next tick reads the settled page.

## What it costs

Every snapshot, in a browser or any other app, reads the title one more time. A window whose title changes while it is read, such as a page with a ticking clock in its title, is read twice on that tick, and skipped if the title changes during the second read too.

This does not fix two smaller causes. An address read from the address bar can be text the user is still typing, and in split view the first web area can belong to the other pane. The title does not change in either case, so this check cannot see them.

## Where to look

- `Sources/RecallScreen/AccessibilityReader.swift`: `snapshot(of:)` and `readWithSteadyTitle`
- `Tests/RecallScreenTests/SteadyTitleTests.swift`
