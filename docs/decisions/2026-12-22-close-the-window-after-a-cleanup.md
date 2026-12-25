# Close Recall's window after a cleanup that removed something

The cleanup by age and by storage limit runs when Recall starts and then every 6 hours. When less than 5 GB is free, recordings past their date can also go in between, at most once an hour. Recall's window closes after a cleanup that removed something, as it does after Delete Recent, so it shows only what is still saved.

## What we chose

- The window closes after a cleanup that removed text, speech, sound or video, also when the cleanup failed halfway. The job reports each removal itself. A cleanup that removes nothing changes nothing on screen.
- While someone is typing in the search field, it waits until the text has not changed for 3 seconds, or a minute while an input method is still composing it.
- Settings shows no recordings, so it stays open. The window closes as soon as the search comes back.
- The words of the search are kept for the next time the window opens, as after a click elsewhere. Keep Open is turned off.
- Meeting notes are typed in their own window, which this never closes. When the search window has the keyboard, macOS would hand it to the next window, and a key meant for the search could land in the note. So the note loses its cursor first. Its text stays.

## Limits

- What was removed can stay visible while the cleanup itself is still running.
- `recall delete` and `recall retention run` work outside the app and close nothing.
- Repairs by the file sweep, such as removing a recording that was cut short, do not close the window.
- A meeting notes window keeps the quotes it already shows.
