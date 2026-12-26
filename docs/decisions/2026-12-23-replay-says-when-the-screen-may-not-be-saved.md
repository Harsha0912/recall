# Replay says when the screen may not be saved

December 23, 2026

Replay said "Recording is on. A new frame usually appears a few seconds after capture" also when the video recorder had stopped, and "The screen may be idle" also when Recall couldn't read the screen. With only pictures off, it said "Recall is not saving the screen now", although the screen's text was still saved. An empty Quick Search promised recent screen moments when Recall couldn't read the screen.

- **A problem:** Replay says "Problem saving the screen" and that new screens may not be saved right now, and points to Settings → Status. "May", because the recorder can recover before its next report. Beside **Live** it says the same, unless a saved picture is showing. Then the picture's age stays.
- **What counts:** the recorders' trouble as `SourceTrouble` reads it from their status lines, a failed read of the screen's text, missing Accessibility and the cleanup before quitting. An earlier failed save doesn't count, because that line can stay for minutes after the recorder recovers. So Replay can miss saves that keep failing; the menu says "Recording Limited" for those. It also counts when the menu says "Not Reading the Screen", when no pictures have come for a while although the screen changed, and when a stuck recorder holds up the whole screen. It leaves out the notice that some part of Recall hasn't answered, because that part may not be the screen.
- **Pictures off:** "Screen video is off. Recall is not saving pictures of the screen now." That is true with and without the text.
- **An empty Quick Search** says the same as Replay when the trouble is with the screen's text. A problem with pictures alone doesn't change it, because text moments still appear.
- **Only words change.** `RecentCapture.init` also decides whether buffered pictures and sound are saved, so it stays as it was. `RecentCapture.shown` is for the words.
