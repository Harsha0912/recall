# Save a still screen after five minutes

A video is saved when the next picture arrives and the video is five minutes old. macOS sends no pictures of a screen that doesn't change, such as a second display with a document on it. Its video could stay in memory for hours. A pause, a crash or a power cut then lost all of it. With **Keep Browser Video Without an Address** on, a video longer than ten minutes was refused.

- The check for free disk space, every 5 seconds, now also looks for videos that are five minutes old and have had 10 more seconds for pictures that still wait for their privacy check. It saves them the way Recall saves early when somebody opens the Timeline. So a stuck video encoder, a delete and a full disk are handled as there.
- The video ends 10 seconds before the check, because an older change has normally arrived by then. If one comes later, the next video starts a few seconds before this one ends. Nothing is lost, because Recall goes by the time of each picture.
- Recall doesn't ask for a new picture. The screen still shows the saved one, and the next change starts a new video. Asking would write the same picture again every five minutes.
- A pause and Delete Recent used to drop such a video from memory, however old its picture was. Now a saved picture stays, unless its video overlaps the deleted range. That is the rule for every other saved video.
- Nothing is saved while recording is paused, held back by a full disk, or the screen is locked.
- Videos of Recall's own windows keep their old rule.

If macOS sends no picture for longer although something changed, that is still missed, as before.

See `aStillScreenIsSavedOnceItsVideoIsFiveMinutesLong` in EarlySaveTests.
