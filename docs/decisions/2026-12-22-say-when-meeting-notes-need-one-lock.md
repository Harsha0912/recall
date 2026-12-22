# Say when meeting notes need one lock

macOS can leave out its lock flag while a Mac is unlocked. Recall then waits until it has seen one real lock on this macOS version before it treats a missing flag as unlocked. Until that happens it doesn't look for calls, so someone who turned meeting notes on could miss their first call without knowing why.

The check stays as strict as before. A missing flag never counts as unlocked by itself. Instead, the Recall menu now says to lock the Mac once, and opens the Settings page that explains it. The line shows only while meeting notes are on, Recall is recording, Call Mode is off and this check is what's missing. It goes away once Recall has seen the lock, and can come back after a macOS update. Unlocking within a few seconds may be too quick for Recall to see it. The line then stays until the next lock.
