# Offer meeting notes again after a gap

December 22, 2026

This replaces three rules: in [Consent for one meeting](meeting-consent.md), that uncertainty and a return from confirmed to possible keep a call without an offer until the app goes quiet; in [the meeting decision](meeting-notes-and-automatic-call-mode.md), that a dismissed call stays suppressed in every case; and in [the Google Meet note](2026-12-21-google-meet-notes-record-the-browser.md), that Recall can ask again only after the browser has stopped using the microphone.

## What went wrong

Recall treated every lost offer like **Skip**. It then asked nothing until the app had stopped using audio completely. Scripted signals showed calls that got no offer:

- The offer came during a microphone check and ran out after 25 seconds, before the person joined.
- They accepted in the lobby, but the call started more than two minutes later.
- One reading was unclear while joining. Teams can say a call is on just before its sound starts, for example.
- A check was slow, or the microphone was missing for a moment.
- The notes ended on one unclear reading, and the call went on.
- A second call started before the app went quiet.

## What happens now

| How the offer or notes ended | Later in the same call |
|---|---|
| Ran out or waited too long before the call was confirmed | One new offer when it is confirmed |
| An unclear or late reading, a missing microphone, or a call that stopped being confirmed | One new offer when a call is confirmed |
| A yes that came too late to count | One new offer when a call is confirmed |
| **Skip**, **Stop Meeting Notes**, or 25 seconds without an answer during a confirmed call | No offer until the app goes quiet |
| Pause, lock, Call Mode, deleting history or refused sound | No offer until the app goes quiet |
| Changing that app's setting while an offer or notes are open, or a direct switch to another meeting app | No offer until the app goes quiet |

The 25 seconds start again when an open offer's call is confirmed, so an offer from the lobby gets its full time in the call. **Skip** or **Stop Meeting Notes** chosen from a menu that was already open still counts, even if the offer or notes had just ended. A late **Stop Meeting Notes** also discards the end of that call if it is still being saved, even when the call ended normally.

A new offer always needs a new yes. The old yes is gone, and answering the old offer does nothing. Nothing is recorded for the notes between the two. While the call is only possible, Recall doesn't repeat an offer, so waiting in a lobby shows it once. If the signal keeps dropping, Recall asks at most four times without an answer, then stops.

With **Always**, a gap before the call is confirmed no longer stops it from starting. Once the call was confirmed and then lost, it stays off until the app goes quiet, as before. Choosing **Always** during a call is a yes for that call, so its sound can start at the next confirmation, even after a gap.

For Google Meet, if a private window or blocked site already stopped the browser's sound, there is no new offer in that call. If the call becomes unclear in the same second the sound stops, Recall may still offer again. The new yes goes through the same privacy check.

## Limits

- Google Meet has no lobby state, so an offer in Chrome's Meet lobby counts as a confirmed call. If it is ignored or skipped there, the real call gets no offer.
- If two meeting apps use audio at once, the signal is unclear. The first app can then offer notes again when it is alone.
- If the setting is turned off and on again during a gap, Recall can offer notes again.
- If muting makes a browser let go of the microphone, unmuting may bring a new offer. Nobody has checked that on a real call.
- After a skip, a second call that starts before the app goes quiet gets no offer, because Recall can't tell it from the first.
- Accepting a new offer starts a new range, and its review replaces the earlier one.
- If another app that Recall doesn't know keeps the microphone in use, it still can't confirm a call and makes no offer.
- A Zoom call that Recall can't confirm gets no second offer.

The tests use scripted signals. No real call has been tried.
