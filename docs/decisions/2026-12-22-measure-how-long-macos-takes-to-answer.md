# Measure how long macOS takes to answer a screenshot

Recall throws away a screenshot that takes longer than 150 ms. How often that happens while macOS is changing the screen filter isn't known on macOS 27.

Recall now times the screenshots it already takes. A time never changes what happens to a picture. Every two minutes, if there are new numbers, one log line says how many were answered, the middle, where the slowest tenth starts, the longest and how many took over 150 ms. It counts screenshots asked for during a filter change, within two seconds after one, and at other times separately. A change on one display counts for all displays. A change macOS hasn't finished after 20 seconds no longer counts, because Recall has given up on it by then.

The times are macOS's own. Recall's 150 ms also includes a short wait on its side, so it throws away slightly more pictures than the line shows. A line is written when an answer arrives, so if macOS stops answering completely, there is no line.

The line holds numbers only: no titles, addresses, app names or pictures.

## Extra screenshots

The screenshots Recall takes use the filter in use. How fast macOS answers one with another filter isn't known either, so Recall takes up to 40 extra ones, 20 with the filter it's changing to and 20 of only its own window, if one is open and approved.

- Only on macOS 27, and only in the app with its normal data folder. Marked test copies, runs with test hooks and the command line take none.
- One at a time, at least 10 seconds apart, one second after a filter change started and only if it's still running. The number taken is kept in the app's preferences, so 40 is the limit for this installation, not for each start.
- The picture is let go as soon as macOS hands it over. The code that receives it passes on only whether it worked. It can't be looked at, held, saved or shared.
- One is asked for only when the newest check allows everything on that display. A change that hides something allows nothing until it's done, on any display. Never while the Mac is locked or the person is away, and never after a pause, a stop or a delete until a new check has started.
- After more than three in a row that took two seconds or longer, no more are taken. If macOS never answers one, no other is asked for until Recall starts again. That one doesn't count as slow, so each start can ask for one more, up to the limit of 40, and each later line shows it as still waiting.
- They only happen in changes that last more than a second, so their times describe slow changes. One could also slow down an ordinary screenshot at the same moment, or the filter change itself. If a change takes 20 seconds, Recall restarts the recording, as it already does.

## This is temporary

Once the question is answered, undo both commits:

- `ExtraScreenshots`, `ScreenshotTimes` and their tests
- their use in `DisplayStream`, `FrameLedger`, `FrameRecorder`, `ScreenCaptureFrameSource` and `LiveSources`
- the helpers only they need: `CaptureGate.isApprovedNow` and `ticket(on:)`, `FrameFlow.clock()`, and `accepts(from:checkedFrom:)` in `FrameHold` and `HeldFrames`
- the two `extraScreenshots` preferences, which the version that takes this out should delete once
