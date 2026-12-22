# A page for what Recall never records

**Settings > Never Recorded** shows the apps and websites Recall leaves out, and adds and removes them. Before, that took editing `config.json` and reopening Recall. The file and its fields stay the same, and entries Recall doesn't recognize are kept and shown.

- A change counts from the click. Until the new list is in use, Recall keeps nothing from the screen: new pictures and text reads are dropped, not saved late.
- Only the screen text and video recorders restart. The video from before the click is saved first, and a video recording that began with an older list keeps no more pictures. Sound keeps running, so a call or a pause doesn't end, start or resume. System sound is checked against the new list at once. What it heard between the click and that check is dropped.
- If a screen recorder doesn't answer, nothing from the screen is kept and Recall says so. Recording starts again when it answers.
- A change made while Recall is still opening its history counts too: the list is read again right before recording starts.
- The Timeline has no separate reason for this short gap. It can say the Mac was locked or asleep.
- An entry added to `config.json` by hand while Recall runs is shown as not in use yet. The next change on the page puts it to use too.
- The Settings sidebar uses the small row size with the same text size, so all twelve pages fit without scrolling. It no longer follows the sidebar icon size chosen in System Settings.
- If the file can't be saved, the list stays as it was and Recall says so.
- What's already saved stays. The page says so, and that the microphone can hear these apps through the speakers.
- Recall's own list of password apps, banks and similar websites is shown and can't be removed.
- The page is never recorded, even with Recall's own windows on.

See NeverRecordedTests in RecallKitTests and RecallAppTests.
