# Record the whole browser during an accepted Google Meet call

This replaces "What is recorded" in [Offer notes for a live Google Meet call, microphone only](2026-12-21-google-meet-notes-use-the-microphone.md). It also replaces the sentence in its limits that says accepting would only mark microphone notes. What it says about the end of a call now applies only when the notes used just the microphone. Otherwise the review waits for the browser's last clip, as it does for Teams. How a live call is recognized stays the same, with the extra checks below.

## The choice

macOS can record one app's sound, not one tab's. The choices were to record only while Meet was the only tab playing sound, to record the whole browser, or to use the microphone only. The owner chose the whole browser, with a yes for every call.

The offer says so before anyone accepts: sound from every tab in that browser is recorded, not only Meet, until the call ends, and another call in that browser can keep it going. The menu item says **Record All Browser Sound During Call**. While it runs, the menu bar shows **Notes**, the menu says **Recording all browser sound**, and **Stop Meeting Notes** ends it. The review says other tabs or another call may be in it.

## Consent

Meet has only Off and Ask. No setting and no earlier yes starts browser sound. An offer nobody answers expires after 25 seconds. Then no browser sound is recorded and no notes are made, while Recall's normal microphone recording goes on. Accepting covers the browser that call is in, until that call ends.

Browser sound uses the same approval, renewal and privacy checks as Teams. A pause, a lock or **Stop Meeting Notes** throws away the unsaved sound. Deleting history, in the app or with `recall delete`, does too, along with a clip that is still being saved. It also ends the notes and forgets their review. A call that ends keeps sound only up to the last time it was confirmed.

## Staying with the call

Recall looks at the browser about once a second, beside the regular call check. It remembers the call's window, room code, page title and, if it can be read, the **Leave call** button.

| What Recall sees | What happens |
|---|---|
| The room is in front, with its button | Goes on |
| Another tab is in front, but a different tab with the call's title or room code is still there | Goes on |
| The room is in front, but the button it had is gone on two looks | Ends |
| The tab went to another page or another room, or was closed | Ends |
| The room is only in a background tab, and another Meet room with its button is in front, on two looks | Ends. The other call isn't recorded, and Recall can ask again only after the browser has stopped using the microphone |
| The browser can't be read for 6 seconds | Ends |
| The browser lets go of the microphone, quits or, in Chrome, loses its connection | Ends at the next check |

The titles and address stay in memory and are never saved or logged by this check.

## Private windows and hidden browsers

The existing privacy check runs before any sound is released. Browser sound stops for the rest of the call, and the notes go on with the microphone, if:

- a private window or a blocked site is open in that browser, or one of its windows can't be read;
- the browser is excluded from recording, or it or Meet's site is hidden from AI apps.

A private window, blocked site or unreadable window in Safari also stops it for a call in Chrome, because Recall can't tie Safari's sound to Safari alone. It does not start again when the private window closes, because Recall would have to guess when that is safe. The review says the sound stopped. This holds even if someone has turned on `recordPrivateWindows`, which still applies to other system sound. The offer makes a promise about private windows, and that setting was chosen before Meet could record a browser.

## When nobody else was heard

If macOS doesn't count a tab's sound as the browser's, or the browser stayed silent, only the microphone is recorded. The review checks whether any system sound was saved during the call. If none was, it says no sound from the browser was recorded, so other people may be missing. The copied meeting context says the same.

Recall says this only in the review. During the call, silence can simply mean nobody has spoken yet, so the menu doesn't guess and the notes go on. Sound without speech isn't saved, so a call with only music also gets the warning. One saved clip, even from another tab, is enough to remove it. If the only browser sound is in a clip that is still being saved, the warning can show until **Refresh**. If browser sound also stopped partway, or the end may be missing, the review says that too.

## Limits

No real Meet call has been tried. The checks use generated pages and scripted signals.

In Chrome, an offer can come before or without a live Meet call: if Meet opens its connection while someone waits in the lobby, or if another tab is on a call while Meet's lobby or a finished Meet page is showing. Accepting that offer starts recording at once: the microphone notes and the sound of every tab in Chrome, including the other tab's call. It goes on until one of the checks above ends it, or until **Stop Meeting Notes**. If the offer isn't accepted, no browser sound is recorded and no notes are made. Recall's normal microphone recording goes on either way.

Recall can see the address of the front tab in each window only, so a blocked site in a background tab can be heard. Finding a private window depends on reading window titles, which can miss one. If a second call is running in another tab of the same browser, Recall may not notice that Meet ended while its page stays open in the background, or in front if Chrome doesn't expose the page's buttons. Chrome gives one signal for all its calls, so Recall can't tell which one is still going unless the other is a Meet room in front. The sound then goes on until the second call ends. A plain page title such as "Google Meet" is ignored, so with only that title the notes end when another tab comes to the front. If only an installed Chrome web app is excluded, its sound may still count as Chrome's. If Meet changes its page title while it is in the background, the notes can end early.
