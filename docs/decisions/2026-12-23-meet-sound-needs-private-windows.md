# Record Google Meet's sound only when private windows are recorded

December 23, 2026

If the settings leave out private windows, which is the default, Google Meet notes use only the microphone from the start. If the settings record private windows, nothing about the recording changes: an accepted call records every tab in that browser.

This replaces "Private windows, blocked sites and hidden browsers" in [Record the whole browser during an accepted Google Meet call](2026-12-21-google-meet-notes-record-the-browser.md) where it says that browser sound runs until Recall sees a private window. What it says about blocked sites and hidden browsers stays. Where that note says that recognized private windows are left out, and where [Offer meeting notes again after a gap](2026-12-22-offer-meeting-notes-again-after-a-gap.md) lists a private window as something that stops Meet's sound, this note is newer.

## Why

Typing an address in Chrome leaves two hidden windows without a title. Recall can't tell them from private windows on another Space, so it refuses the browser's sound. Notes then usually lost the other people for the whole call, after an offer that had promised their sound.

Guessing that such a window is not private could record a private one. So no privacy check changed, and the offer now promises only what Recall can keep.

## The rule

- `MeetingAccess.leavesOutSound` holds the rule. `MeetingAccess.soundSource` asks it before the offer and before each renewal, about once a second.
- If the setting changes to leaving private windows out during a call, the sound stops and stays off for that call. The unsaved part is thrown away and the notes go on with the microphone. If the microphone is off, the notes end.
- If it changes the other way, the sound does not start by itself. That takes a new offer and a new yes.
- If it changes while an offer with sound is open, a new offer replaces it at the next check, and a yes to the old one does nothing. A yes just before that check starts notes with only the microphone.
- If the microphone is off and private windows are left out, there is nothing to record, so there is no offer.
- No sound was promised, so none was lost: if microphone notes end because of an unclear reading or a missing microphone, Recall offers them again in the same call, as it does for any other gap. There are two exceptions: the browser or Meet was hidden before the first check after the yes, or the setting changed between an offer without sound and the yes.

Recall reads this setting when it starts, so today it changes only after quitting and reopening. The rule does not depend on that.

## What the person sees

The offer gives the reason. The menu says **Use My Microphone Only** and then **Microphone notes**. The review says Google Meet's sound wasn't added, so other people may be missing. Settings and the README say the same. None of them suggests recording private windows to get the sound, because then private windows are recorded everywhere.

When private windows are recorded, the offer now says that they are included.

## What it costs

With the default settings, Meet notes never include the other people through the browser's sound, also in the calls where it would have worked. The microphone may still hear them from the speakers.

If the microphone restarts during the call, for example because headphones connect, the notes end and Recall asks again when it is back. Working browser sound used to bridge that.

Zoom, Teams and Webex record as before. Every offer without sound, Zoom's too, now says that other people may be missing, that the microphone can hear them through the speakers, and to get consent. It used to say that the others aren't included.

## Tests

`MeetPrivateWindowsTests` covers the offer, the menu and the review with both settings, a change in each direction and the other apps. `theSettingsFileDecidesBeforeEachBrowserSound` in `MeetCallTests` covers the older reasons. All of them use made-up calls. No real Meet call has been tried.
