# An update waits while you're on a call

An update waited for call mode and for meeting notes, but both are off until someone turns them on. An automatic update could restart Recall in the middle of an ordinary call, because people on a call often don't touch the keyboard for 90 seconds.

When an update is ready to restart Recall, Recall now also asks macOS which apps use sound. It waits while Zoom, Teams, Webex or FaceTime uses the microphone or plays sound, and while a browser Recall knows, Slack, Discord, WhatsApp, Signal or Telegram uses the microphone. It checks again every few seconds. Update Now also checks at the end of its 10-second notice, and an automatic update checks once more just before it installs. Recall says "Waiting for your call to end." This also holds when the library failed to open.

When a detected call ends, the update also waits until its last words are saved, or until Recall knows they can't be. If neither happens within three minutes, for example because the speech check is stuck, the update stops waiting. Quitting still drops words that aren't saved yet, as [the end of a call](2026-12-21-save-the-last-words-when-a-call-ends.md) explains.

This needs no new permission. Nothing is recorded, saved or shared, and it doesn't turn meeting notes on.

## Why a list

Some apps keep the microphone open all day, such as dictation and other recorders. If any microphone use counted, an update would never install on those Macs.

## Limits

- A call in an app that isn't on the list isn't noticed. Call mode still holds the update.
- A call in a browser or chat app that closes the microphone while muted isn't noticed while it's muted.
- A call that starts in the moment between the last check and the restart isn't noticed.
- The check runs on the main thread, only while an update is ready to install. It took about 10 ms on one Mac with 48 processes in macOS's audio list. If macOS's audio service stalls, Recall's menu could freeze until it recovers. An old cached answer would be worse, because it could miss a call that just started.
- Apps that show web pages with Apple's engine can look like Safari. One that keeps the microphone open that way holds the update.
- A web page that keeps the microphone open holds the update. Quitting Recall may install it.
- It needs macOS 14.2.

See `UpdateCallCheck`.
