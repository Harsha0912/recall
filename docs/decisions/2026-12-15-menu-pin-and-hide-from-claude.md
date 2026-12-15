# Pin windows and hide an app’s screen from AI

RECAL-143 adds two actions below Search Recall. Pin This Window uses the registered pin shortcut’s action. Hide [app] from AI targets the app in front when the menu opens. The menu shortens long names and exposes the full target to VoiceOver. It omits the submenu when there is no usable target or the session is locked or asleep.

## Which records stay hidden

A timer protects screen content for 15 minutes, one hour or until the next local midnight. Recall saves the app identifier and the start and end instants in `aiHiddenIntervals`. The start counts and the end does not. Changing a timer keeps its original start. Removing one stops the timer and keeps the elapsed period private. A merged record that overlaps a protected period stays hidden in full.

Always adds the app to `claudeHiddenBundleIDs`. It covers earlier and later screen history while active. Removing Always can reveal history again. It cannot clear a past timed interval. Settings → Hidden Apps shows active timers and permanent entries. Site rules still use `claudeHiddenHosts`.

## What stays available

Recording continues. Local search and the search page keep showing the app. These rules apply to screen records attributed to the app, including linked frames and pins. They do not mask unrelated windows in a screenshot, hide audio transcripts or take back information already shared. They do not replace capture exclusions.
