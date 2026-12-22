# An update waits while you're on a call

An update waited for call mode and for meeting notes, but both are off until someone turns them on. An automatic update could restart Recall in the middle of an ordinary call, because people on a call often don't touch the keyboard for 90 seconds.

When an update is ready to restart Recall, Recall now also asks macOS which apps use sound. It waits while Zoom, Teams, Webex or FaceTime uses the microphone or plays sound, and while a browser Recall knows, Slack, Discord, WhatsApp, Signal or Telegram uses the microphone. It checks again every few seconds. Update Now also checks at the end of its 10-second notice, and an automatic update checks once more just before it installs. Recall says "Waiting for your call to end." This also holds when the library failed to open.

This needs no new permission. Nothing is recorded, saved or shared, and it doesn't turn meeting notes on.

## Why a list

Some apps keep the microphone open all day, such as dictation and other recorders. If any microphone use counted, an update would never install on those Macs.

## Limits

- A call in an app that isn't on the list isn't noticed. Call mode still holds the update.
- A call in a browser or chat app that closes the microphone while muted isn't noticed while it's muted.
- A call that starts in the moment between the last check and the restart isn't noticed.
- The check runs on the main thread. It took about 10 ms on one Mac with 48 apps in the list. A cached answer would be out of date exactly at the end of the notice.
- A web page that keeps the microphone open holds the update. Quitting Recall may install it.
- It needs macOS 14.2.

See `UpdateCallCheck`.
