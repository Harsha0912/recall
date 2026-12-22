# Measure how long macOS takes to answer a screenshot

Recall throws away a screenshot that takes longer than 150 ms. How often that happens while macOS is changing the screen filter isn't known on macOS 27.

Recall now times the screenshots it already takes. It takes no extra ones, and a time never changes what happens to a picture. Every two minutes, if there are new numbers, one log line says how many were answered, the middle, where the slowest tenth starts, the longest and how many took over 150 ms. It counts screenshots asked for during a filter change, within two seconds after one, and at other times separately. A change on one display counts for all displays. A change macOS hasn't finished after 20 seconds no longer counts, because Recall has given up on it by then.

The times are macOS's own. Recall's 150 ms also includes a short wait on its side, so it throws away slightly more pictures than the line shows. A line is written when an answer arrives, so if macOS stops answering completely, there is no line.

The line holds numbers only: no titles, addresses, app names or pictures. Nothing is stored.

This is temporary. Remove `ScreenshotTimes` and its use in `DisplayStream` and `FrameLedger` once the question is answered.
