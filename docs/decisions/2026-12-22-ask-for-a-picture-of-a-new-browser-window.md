# Ask for a picture of a new browser window while the filter changes

Status: accepted, December 22, 2026. It only runs when `checkedBrowserWindows` is on, and that is off.

With that switch on, the filter names only the browser windows Recall has checked. A new window is missing from pictures until it has been checked and macOS has changed the filter. The check takes about 0.1 to 0.4 seconds. On a real Mac with macOS 27 a change usually took 4 to 6 seconds, and 8 to 12 in the first minute after Recall started. Until now nothing else was checked while it ran.

## What we chose

- **One requested picture with the new filter.** `SCScreenshotManager` takes its own filter, so Recall asks for one picture just before it asks for the filter change. It doesn't wait for the change.
- **Only when windows are added.** If anything has to be hidden, no picture is asked for and the change goes first, as before.
- **The picture is judged by its own filter.** Its ticket holds the check it was taken with. The windows on screen must pass that check when the picture is asked for and again when it arrives, within 150 ms.
- **It is dropped when anything changes meanwhile:** a newer check, a filter change that ends, a window that has to leave, a stop, a delete or a display change. It then waits for the next check like every other picture.
- **The next check looks at the picture's own filter.** The stream may never have shown the new window, so comparing with the stream isn't enough. A held requested picture is dropped if the next check hides anything its own check allowed, or if a browser window in it is no longer listed.
- **Nothing is saved when there is nothing to see.** This follows [Skip pictures with nothing to see](2026-12-22-skip-pictures-with-nothing-to-see.md), but looks at the picture's own filter. The filter still in use may show nothing on a display while the new one shows the new window. If its own filter shows nothing, no picture is asked for, and one that arrives anyway isn't saved. A window that really is black stays.
- **A changed sound sign counts as a new title.** If only the speaker sign at the end of a checked window's title changes, no picture is asked for with the old check, and one that arrives is refused. Recall checks the window again and then asks with the new check, as after any other title change.
- **No child windows.** `includeChildWindows` belongs to the stream configuration, not the filter. With it on, the picture could show sheets and pop-ups that nobody checked, so nothing is asked for unless the stream was started with it off. That needs macOS 14.2.
- **Repeated while the change runs.** Every 2 seconds after a picture that was kept. After one that wasn't, Recall waits half a second, then twice as long each time, up to 4 seconds. There is never more than one waiting for each display, so a slow Mac doesn't collect requests.
- **New windows are checked during the change.** If another window opens, or a title changes, Recall checks again. The first four checks are at least half a second apart, later ones 2 seconds. If a check fails, it is tried again. If windows were only added, the next picture uses the new filter. If the stream may show something that has to be hidden, the gate closes at once. It stays closed when the running change ends, and opens only after a later check has succeeded, with the usual 2 seconds to settle. If that check needs a filter change too, the gate stays closed for that change as well, usually 4 to 6 seconds more, and no early pictures are asked for meanwhile. If only a requested picture could show it, the requests end and only the requested pictures are dropped.
- **Never two filter changes at once.** Apple's documentation says nothing about overlapping calls to `updateContentFilter`, so the second change still waits for the first.

## What it costs

Each new window costs at least one full picture and one extra check after the change, so the picture is saved soon. A 14-second change costs about 7 pictures.

During a change Recall also checks the windows again when something changes: up to four quick checks, then at most one every 2 seconds. Without this it wouldn't check at all until the change ends.

If one of those checks can't read a window the stream may show, even for a moment, Recall treats it as a window that has to go. Every held picture is dropped, and pictures are refused until 2 seconds after the next good check. Without these checks, the earlier pictures would have been kept. This is the safe side, so it stays. Recall counts how often it happens, how many held pictures it cost, and both numbers again for the times when the next check had nothing to hide. Those numbers go to the log and the status, without titles or addresses.

While the gate is closed, Recall checks every 2 seconds even when nobody is using the Mac.

## Check before switching it on

- **Does a single screenshot obey `includeChildWindows = false`?** Nobody has tested that yet. If it doesn't, a requested picture could show sheets and pop-ups that nobody checked. The switch stays off until this has been checked on a real Mac.

## Limits

- A picture is saved only after the change has ended and one more check has passed. If another window is in front by then, it is dropped, like any other picture.
- A window whose address can't be read yet isn't allowed yet. It is looked at again by the next check, up to 2 seconds later.
- Nobody has measured how fast macOS 27 answers a picture request while it changes a filter. If that takes more than 150 ms, the picture is dropped, and the window appears when the change ends, as it would without this.
- If macOS never answers a request, that display gets no more requested pictures until recording starts again. The stream goes on as usual.

Tests are in `NewWindowPictureTests.swift`, `RequestedPictureRuleTests.swift` and `RequestedPictureRandomTests.swift` and use made-up windows, a made-up clock and a made-up display.
