# Read text by OCR from the visual record's frames when Accessibility gives almost none

## What we chose

When the window in front gives fewer than 20 letters of Accessibility text, the screen text recorder reads its text with Apple's Vision framework from a frame the visual record already captured and released. The text is saved as a moment with source `ocr`, after the same exclusion check, change check and redaction as Accessibility text.

- Pixels come only from `RecentFrames`: the newest frame per display that passed the hold (`CaptureGate`, `HeldFrames`), the capture filter, `FrontWindowCheck`, change detection and video append. A frame without the hold's stamps, or whose filter hides the front window, is never kept.
- The window must also pass the text path's own check, `ScreenPrivacy.reason`: excluded apps, blocked sites, a browser without a readable address, private windows unless `recordsPrivateWindows` is on, Tor Browser. Paused, away and text only turn OCR off and drop what it holds.
- The frame must show the same window as the Accessibility snapshot: same process, same place within 2 points, matching title, and newer than the tick before that window came to the front.
- At most one read runs at a time, on a serial utility dispatch queue. Each window is read at most once every 5 seconds. A picture whose 160 x 90 fingerprint matches the last one is not read again. A window change cancels the read and drops its result.
- There is no config switch. OCR is on whenever the visual record is on.

## Why

Games, remote desktops, canvas apps and pictures of text gave Recall only a window title, while the visual record already held their pixels. Reading from those frames adds no new screen capture, no screenshot call and no permission prompt, and only uses frames the encoder accepted. OCR can finish before the video segment is saved. If the segment later fails to save, the text may still be searchable. Running the text path's exclusion check on top means OCR never saves text from a window whose Accessibility text would have been refused.

This re-implements the design of the unmerged `ocr-fallback` branch on current main. It is smaller: no tier policy, no config key, no power check, no change to how `MomentStore.update` writes rows. An OCR moment never merges into an Accessibility moment, so the `source` column of a stored row never changes.

## What it costs

- CPU. `recall visual spike --synthetic --ocr` measured 324 ms for accurate Vision on a whole 4112 x 2658 frame (DECISIONS.md, 2026-11-29). A crop of one window is at most that. With one read per window every 5 seconds, the worst case is about 6% of one core at utility priority, and only while a window with no Accessibility text is in front and changing. Most windows have Accessibility text and cost nothing. That is why it is on without a switch. It has not been measured on a real screen.
- Memory. One frame reference per display, which the visual record allocated anyway, and the last text and fingerprint of up to 32 windows.
- Latency. OCR text arrives about 2 to 6 seconds after the window comes to the front: the frame waits in the hold, the read runs, and the text is used on the next tick. The first tick usually saves a title-only moment.
- Accuracy. Vision misreads characters. A misread secret can slip past the redactor, and a misread word is not found by search. Accurate mode is used because fast mode misread too much in the blur test.
- No OCR without the visual record. Text only mode keeps title-only moments for these windows, as before.
