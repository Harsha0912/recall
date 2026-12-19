# Opt-in context time marker prototype

The marker selects an interval of recording that is already running. It never starts recording. With image sharing and a video trial on, copying can [save existing video segments early](2026-12-19-save-marked-frames.md), including frames before and after the interval. A subsequent pause leaves saved segments in the library. A clean double-Fn starts the interval. A second double-Fn stops and copies exactly `$recall-context from <ISO 8601> to <ISO 8601>`, with UTC dates and milliseconds. The final Fn release timestamp sets each boundary, even when event delivery is delayed. This works across midnight. It never pastes or sends anything. Times are held in memory only. Clipboard history is controlled by the user’s system.

The setting defaults off for each launch. Nothing installs an event monitor or accesses the clipboard at initialization. Enabling uses existing Accessibility access only. No API requests permission. Global monitoring is best effort. Fn/Globe behavior varies with keyboard and macOS settings, including system Dictation shortcuts. Events always pass through. The prototype cannot guarantee macOS will deliver Fn transitions, even if monitor creation succeeds. Settings explains that limitation and offers manual Start Marking, Stop and Copy, and Cancel. It does not alter system shortcuts. No event characters, names, or key contents are read or retained. Only Fn transitions and interruption signals reach the state machine. Other keys, modifier chords, repeated down transitions, and mouse-down events break the gesture. Caps Lock's latched state does not invalidate Fn.

## When marking is available

Enable the prototype under Settings → Advanced. While Recall is recording and the session is unlocked and awake, the menu offers Mark Context Start. The menu bar then reads Marking. End with the same gesture or choose Stop and Copy Time Range. Cancel Context Marker discards the bounds. A failed copy has an error in Settings.

A pause, lock, sleep, uncertain session or unavailable data cancels the marker and removes its event monitors. Old callbacks and events from before resumption are ignored. A later wake or resume starts with no interval. Changing the wall clock backwards cannot produce a reversed interval. The marker checks availability on actions and lifecycle changes, and never changes recording or sharing policy. Ordinary input resets only a partial gesture.

Tests inject time, gesture transitions, session eligibility and clipboard writes. Delivery of Fn/Globe events still depends on the keyboard and system settings.

The current session must pass the existing calibrated lock check. Some systems omit the lock key while unlocked. Until the recorder has observed a reliable lock notice on the current macOS build, an absent key leaves the marker unavailable. An unknown display or another console user always disables it. This read does not change calibration or unlock the recorder.
