# Skip pictures with nothing to see

When the filter shows no visible window, macOS still sends a picture and marks it complete. On a cloud Mac with macOS 26.6.2 and a full-screen page it was black, for a filter with only a few hidden apps, with no apps, and with every app except the one in full screen. Recall kept such pictures, and Search could show one beside a result.

- **While recording:** a picture is dropped when nothing on that display can be seen through the filter, and either left-out windows cover at least 90% of the display or a window there belongs to an app the filter doesn't know. `recall status` counts it as "nothing to see".
- An app is unknown just after it opens, or when macOS briefly gives a short list of apps.
- What counts is the filter macOS is using for that display, not the newest list. A change can take 4 to 12 seconds, and nobody knows when macOS starts using it. So while it is on its way, and for 0.1 seconds after it lands, a picture is dropped only when either filter shows nothing and every pixel is black. Recall then asks for one afterwards. The pixels are read only in that case. After a failed change macOS may use either filter, so the picture is dropped only if none of them shows anything. A failed change that is no longer wanted is forgotten.
- This is decided from the windows on screen when the picture arrives, not when it is saved a few seconds later.
- Once something can be seen again, Recall asks macOS for one picture, as it does for [a page that stayed still](2026-12-22-ask-for-the-picture-a-still-page-missed.md). It asks for nothing while there is nothing to see.
- A picture stays when any other allowed window, dialog or menu is on that display. The desktop, Dock, menu bar, windows under 100 points wide or high, and windows with no opacity don't count. Notification Center doesn't either: while a notification shows, its see-through window covers the whole display. A picture with only a notification, or only its open panel, over left-out windows is dropped. A window that reaches less than 100 points onto a display doesn't count there.
- Being dark is never enough to drop a picture, so a really dark window stays. A black window that opens during a change can lose its pictures until the change lands.
- **In Search:** a result shows no picture when every pixel of its small copy is black, at most 3 of 255. This covers pictures saved before this change. Nothing is deleted.

What it doesn't do:

- A see-through window with some opacity that covers the screen looks like any other window. From an allowed app it keeps a black picture. From a left-out app it costs the picture of the bare desktop.
- A left-out window that covers 90% of the display without being full screen costs the picture of the desktop around it.
- While filter changes keep failing, a black picture can still be kept.
- Panels at the Dock's level and desktop widgets don't count as something to see.
- A left-out window above the usual window levels doesn't count as covering the display.
- A picture of the bare desktop is lost while an app the filter doesn't know has a window on it.
