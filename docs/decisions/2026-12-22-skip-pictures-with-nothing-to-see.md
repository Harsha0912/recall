# Skip pictures with nothing to see

A blocked page in full screen is left out of the picture, so macOS draws an almost black one. Recall kept it, and Search could show it beside a result.

- **While recording:** a picture is dropped when a window is left out of a display and nothing else can be seen there. `recall status` counts it as "nothing to see".
- A window also counts as left out while its app is missing from the filter: just after it opens, or when macOS briefly gives a short list of apps. Once something can be seen again, Recall asks macOS for one picture, as it does for [a page that stayed still](2026-12-22-ask-for-the-picture-a-still-page-missed.md). It asks for nothing while there is nothing to see.
- This is decided from the windows on screen when the picture arrives, not when it is saved a few seconds later.
- A picture stays when anything else is on that display: another window, a dialog, a menu, or one of Recall's own windows. The desktop, the Dock, and anything under 100 points wide or high, such as the menu bar, don't count.
- How dark a picture is never decides whether it is recorded, so a really dark window stays.
- **In Search:** a result shows no picture when every pixel of its small copy is black, at most 3 of 255. This covers pictures saved before this change. Nothing is deleted.

The costs:

- A picture of the bare desktop behind a left-out window is no longer kept, and neither is one with only a very small menu or panel.
- A picture that arrives just after its only visible window closed can be dropped too.

Checked with generated pages in Safari on a cloud Mac with macOS 26.6.2.
