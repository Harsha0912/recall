# Offer notes for a live Google Meet call, microphone only

Meeting notes now work for Google Meet in Chrome and Safari. For these two browsers, this replaces what [Meeting presence sources](2026-12-19-meeting-presence-sources.md) says about leaving out browsers, not reading pages, not tying helpers to their app and not remembering an earlier answer.

## What is recorded

Nothing new. Accepting an offer marks a range of the microphone transcript, as Zoom's notes do. The browser's sound is never recorded.

macOS can record a whole app, not one tab. Recording Chrome or Safari during a Meet call would also pick up a video or another call in a different tab. Whether to do that, and how, is still open. The offer and the review say that the other people aren't included yet.

Meet offers only Off and Ask. **Always** is left out, because someone who picks it now would be agreeing to microphone notes, and a later version that adds sound must not reuse that choice.

## Which page counts as a live call

The address must be `meet.google.com` with a room code. The home page and other Meet pages have none. The lobby and the page after a call can keep the same address, so the address alone is not enough:

- **Chrome** must be using the microphone and hold the sleep assertion named `WebRTC has active PeerConnections`. In a generated call on a cloud Mac with Chrome 159, the assertion was missing while only the microphone was on, present while connected, including with the microphone muted, and gone once the call closed.
- **Safari** holds no such assertion. The page must show a button labelled **Leave call**, and Safari's media helper must be using the microphone. Meet translates that label, so other languages get no offer.

Recall reads the open page's address only while a browser is using the microphone, and this check never saves it. The check runs beside the regular call check, so a slow browser can't hold that up.

## What is left out

Your exclusions decide before any page is read:

- If the browser is excluded or hidden from AI apps, Recall reads none of its windows for this.
- If `meet.google.com` is excluded or hidden, there is no offer, and no page is read to look for one.
- A private window is recognized by its title, and is skipped before its address is read. A window without a readable title is skipped too. If you chose to record private windows, they count like any other.

What is hidden from AI apps is read again at every check, so hiding the browser or the site during a call ends its notes. Exclusions are read when Recall starts, like everywhere else in Recall, so a new exclusion counts after a restart. If the settings can't be read, there is no offer.

## One yes, one room

A yes, a **Skip** or a **Stop** belongs to one room. Recall keeps the room code in memory only and never saves it. While notes are on, it looks at the browser's windows about every 2 seconds. When it sees a different room, the notes end, and the new room gets its own offer.

macOS lets Recall read the address of the page showing in each window, but not of a tab in the background. So:

- The Meet tab can go to the background. As long as no other room shows, the notes go on.
- If the call's room and another room both show, the one with the **Leave call** button is the call. If neither or both have it, the notes end.
- If only another room shows, the notes end, even if that is just its lobby and the first call goes on in the background.

## A gap in the microphone

Changing to AirPods can make a browser let go of the microphone for a moment. That is not the end of the call, so a **Skip** or **Stop** still counts afterwards. In Chrome, the gap lasts while the connection assertion is there. Safari has none, so there it lasts while Safari plays sound, and for at least 10 seconds. Notes that were on end at the gap, as they do for Teams.

The call ends when the browser lets go of the microphone or, in Chrome, when the assertion goes.

If anything is unclear, such as two browsers using the microphone or missing Accessibility access, there is no offer.

## The end of a call

The microphone keeps recording after a call, but the last words take a while to appear. A clip stays open until 3 seconds of quiet, or up to 30 seconds of talking, and then waits to be transcribed. For Zoom and Meet, the review says its coverage is incomplete until that is done, and then refreshes itself. Every microphone clip from the start of the review until Recall noticed the end must have its words. A clip that is still being checked for speech counts as open, however long that takes. If it all takes more than 10 minutes, or any microphone clip fails to save meanwhile, the warning stays.

The warning also stays in these cases:

- Someone was speaking as the call ended, or spoke between Recall's last check and noticing the end. The review leaves that speech out.
- The notes ended through a pause, a lock or **Stop Meeting Notes**. A pause drops the clip that was still open.

## Limits

No real Meet call has been tried. Some room changes can't be seen: a room that only ever opens in a private window, on another desktop, or in a window whose address can't be read. If that happens while the browser stays connected and keeps the microphone, the first room's notes go on until the call ends. In Safari, sound from another tab after a call keeps a **Skip** for that same room.

If Meet opens its connection while someone waits in the lobby, Chrome would get an offer early. If another tab is connected to a different call while Meet's lobby or a finished Meet page is showing, the same can happen. If another tab in that browser keeps using the microphone after Meet ends, and in Chrome is also connected, the notes go on until it stops. A dropped connection can end them early. Accepting would only mark microphone notes. If Meet lets go of the microphone when it is muted, the notes end there. Safari does not say which app its media helper belongs to, so another app using the same system helper could keep a Safari call's notes going.
