# Skip pictures with nothing to see

A blocked page in full screen is left out of the picture, so macOS draws an almost black one. Recall kept it, and Search could show it beside a result. The README already says no frames are kept while a private window or a blocked site is in front.

- **While recording:** when the front window is left out and no other window is visible on that display, the picture is dropped. The status line then gives the usual reason, such as "blocked site in front". If the page became allowed after the picture was taken, the reason is "front window changed".
- A picture stays when anything else can be seen on that display: another window, a dialog, or one of Recall's own windows. The Dock, the menu bar and strips under 100 points don't count.
- How dark a picture is never decides whether it is recorded, so a really dark window stays.
- **In Search:** a result shows no picture when every pixel of the small copy is black, at most 8 of 255. This covers pictures saved before this change. Nothing is deleted.

The cost is a picture of the bare desktop behind a left-out window, which is no longer kept.

Checked with generated pages in Safari on a cloud Mac with macOS 26.6.2.
