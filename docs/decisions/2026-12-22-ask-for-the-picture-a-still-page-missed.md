# Ask for the picture a still page missed

Status: accepted, December 22, 2026

macOS sends a picture only when the screen changes. When a page opens, its title is new, so that picture is dropped until the title has been checked. If the page then stays still, no other picture comes. In a test with made-up pages in Safari, 3 of 16 pages open for 28 seconds had no picture. The text was saved.

- Recall remembers the last screen change that arrived on each display. A picture taken at or after that change and let through clears it. If that picture is then dropped because the front window changed, the page counts as missed again. Other late reasons, such as an address that could not be read, do not bring it back.
- If the change is still there after 1 second, Recall asks macOS for one picture. It asks only when no picture of that display is waiting, the filter has settled, every new window has been checked and the windows on screen pass the check.
- The picture goes through the same checks as any picture Recall asks for: the same filter, windows, titles and front window, within 150 ms. If the page changed meanwhile, it is dropped.
- The filter is never changed for this, because on macOS 27 a filter change keeps the system's capture service busy for minutes. One picture does not.
- Each change gets at most 3 requests, 5 seconds apart, because a busy Mac can take longer than 150 ms. If all three fail, it gets no picture until the screen changes again. Pages opened quickly after each other get one picture, for the last.
- Recall's status counts these requests as "asked for".
- A requested picture does not count toward the usual gap between pictures, so it never costs the next normal one. One that is older than the last saved picture is dropped.
- Nothing is asked for while recording is paused or the screen is locked. Steady recording is unchanged, because it already takes a picture every second.
- A small change on a page that macOS does not report at all is still missed.
