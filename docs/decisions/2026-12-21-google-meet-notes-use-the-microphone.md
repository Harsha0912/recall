# Offer notes for a live Google Meet call, microphone only

Meeting notes now work for Google Meet in Chrome and Safari. For these two browsers, this replaces what [Meeting presence sources](meeting-presence-sources.md) says about leaving out browsers, not reading pages, not tying helpers to their app and not remembering an earlier answer.

## What is recorded

Nothing new. Accepting an offer marks a range of the microphone transcript, as Zoom's notes do. The browser's sound is never recorded.

macOS can record a whole app, not one tab. Recording Chrome or Safari during a Meet call would also pick up a video or another call in a different tab. Whether to do that, and how, is still open. The offer and the review say that the other people aren't included yet.

Meet offers only Off and Ask. **Always** is left out, because someone who picks it now would be agreeing to microphone notes, and a later version that adds sound must not reuse that choice.

## Which page counts as a live call

The address must be `meet.google.com` with a room code. The home page and other Meet pages have none. The lobby and the page after a call can keep the same address, so the address alone is not enough:

- **Chrome** must be using the microphone and hold the sleep assertion named `WebRTC has active PeerConnections`. In a generated call on a cloud Mac with Chrome 159, the assertion was missing while only the microphone was on, present while connected, including with the microphone muted, and gone once the call closed.
- **Safari** holds no such assertion. The page must show a button labelled **Leave call**, and Safari's media helper must be using the microphone. Meet translates that label, so other languages get no offer.

Recall reads the open page's address only while a browser is using the microphone, and this check never saves it. The check runs beside the regular call check, so a slow browser can't hold that up. After a call is recognized, it no longer needs to be the front tab. The call ends when the browser lets go of the microphone or, in Chrome, when the assertion goes.

If anything is unclear, such as two browsers using the microphone or missing Accessibility access, there is no offer.

## The end of a call

The microphone keeps recording after a call, but the last words take a while to appear. A clip stays open until 3 seconds of quiet, or up to 30 seconds of talking, and then waits to be transcribed. For Zoom and Meet, the review says its coverage is incomplete until that is done, and then refreshes itself. If it takes more than 10 minutes, or a clip fails to save meanwhile, the warning stays.

The warning also stays in these cases:

- Someone was speaking as the call ended, or spoke between Recall's last check and noticing the end. The review leaves that speech out.
- The notes ended through a pause, a lock or **Stop Meeting Notes**. A pause drops the clip that was still open.

## Limits

No real Meet call has been tried. If Meet opens its connection while someone waits in the lobby, Chrome would get an offer early. If another tab is connected to a different call while Meet's lobby or a finished Meet page is showing, the same can happen. If another tab in that browser keeps using the microphone after Meet ends, and in Chrome is also connected, the notes go on until it stops. A dropped connection can end them early. Accepting would only mark microphone notes. If Meet lets go of the microphone when it is muted, the notes end there. Safari does not say which app its media helper belongs to, so another app using the same system helper could keep a Safari call's notes going.
