# Very long windows save the newest text

Recall reads up to 50,000 characters or 4,000 parts of a window. A longer window used to keep its top, so a long Terminal session kept hours-old output and lost what was on screen.

- **Terminal, editors and documents:** a text area that is too long keeps what is on screen and the text just above it, up to the same limit.
- **Long lists and web pages:** the part on screen is kept, in the window's own order. Embedded sites and password fields are left out by the same checks as before.
- **Shorter windows** are read exactly as before. The app is only asked what is on screen after a window turns out to be too long.
- **An app that can't say what is on screen** is read from the top, as before.

Text further up in a very long window may no longer be saved. On a long page, that includes a draft in a field that is scrolled off screen.

A read that runs out of its half second in a long list or a web page counts as too long. A long chat list needs more than 50 rows. A window with fewer, very long rows, or one single text that is too long and isn't a text area, is still read from the top. So is an app that says all of its text is on screen.

## The new edges

Text can now be cut at its start as well as its end. The start moves down to a whole row where masking gives the same answer with and without the text before it. If no such row is near, the window is read from the top. Every place where something was skipped in a list or page counts as an edge. Up to 1,000 characters above such an edge are read only to check the masking, and are never saved. If they change what gets masked below, the rows they reach are dropped. If they can't be read, the first visible row is dropped too, and still counts for the masking of the rows below it. An icon or button without text also counts as skipped, so a row beside it that looks like a password, a card number or an option may be dropped. The rows at those edges follow the rules in [Finish every window read the same way](2026-12-22-finish-every-window-read-the-same-way.md).

## Reading a long window again

Recall remembers that the window in front is long and asks for the visible part first. The window is read in full again every 10 seconds, because it can become short. When an app that answered before can't answer, its last visible part counts for up to 30 seconds, so a slow answer doesn't save the top. After that the top is read. A page that has just become short can be saved in part until the next full read.

## No near copies

A long window that changes after more than a minute used to start a full moment again. That was rare while only the top was saved, because the top hardly changes. The newest part changes with every new line, so Recall now saves only the new lines when both reads kept the newest part and share most of their lines. If nothing is new, nothing is saved. Coming back from another app still saves the window once in full, as before. The lines are picked after masking, as in [A long window past the merge cap saves only its new lines](2026-12-15-a-long-window-past-the-merge-cap-saves-only-its-new-lines.md).

## Search and AI apps

The descriptions of the search and timeline tools say that a very long window may be saved in part, and that missing text proves nothing. The general instructions have no room left within their 2,048 bytes.
