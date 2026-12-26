# A page for what Recall never records

**Settings > Never Recorded** shows the apps and websites Recall leaves out, and adds and removes them. Before, that took editing `config.json` and reopening Recall. The file and its fields stay the same, and entries Recall doesn't recognize are kept and shown.

- A change counts from the click. Until the new list is in use, Recall keeps nothing from the screen: new pictures and text reads are dropped, not saved late.
- Only the screen text and video recorders restart. The video from before the click is saved first, and a video recording that began with an older list keeps no more pictures. Sound keeps running, so a call or a pause doesn't end, start or resume. System sound is checked against the new list at once. What it heard between the click and that check is dropped. When a newly left out app is running, or a browser with a newly left out website is playing sound, up to about two seconds from before the click and two seconds after the check can go too, from every app. In a call recorded without Call Mode, any change can leave a short gap, and its notes can then say something is missing.
- If a screen recorder doesn't answer, nothing from the screen is kept and Recall says so. Recording starts again when it answers. Until then the menu says the screen isn't being recorded, not only the video.
- A change made while Recall is still opening its history counts too: the whole settings file is read again right before recording starts, and recording starts from that second reading, never from the first. Only the keyboard shortcuts stay from the first one.
- The Timeline has no separate reason for this short gap. It can say the Mac was locked or asleep.
- An entry added to `config.json` by hand while Recall runs is shown as not in use yet. The next change on the page puts it to use too.
- The Settings sidebar uses the small row size with the same text size, so all twelve pages fit without scrolling at the usual window size. It no longer follows the sidebar icon size chosen in System Settings.
- If the file can't be saved, the list stays as it was and Recall says so. If the file is gone while Recall still uses apps or websites from it, the page says so and can't change anything. It can't tell when another part of Recall has written a new file without the list in the meantime.
- What's already saved stays. The page says so, and that the microphone can hear these apps through the speakers.
- Recall's own list of password apps, banks and similar websites is shown and can't be removed.
- The page is never recorded, even with Recall's own windows on.

See NeverRecordedTests in RecallKitTests and RecallAppTests.
