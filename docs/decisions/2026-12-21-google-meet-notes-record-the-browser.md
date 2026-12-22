# Record the whole browser during an accepted Google Meet call

This replaces "What is recorded" in [Offer notes for a live Google Meet call, microphone only](2026-12-21-google-meet-notes-use-the-microphone.md). It also replaces the sentence in its limits that says accepting would only mark microphone notes. What it says about the end of a call now applies only when the notes used just the microphone. Otherwise the review waits for the browser's last clip, as it does for Teams. How a live call is recognized and what is left out stay the same, with the changes below. This note also replaces what that one says about hiding the browser or the site during a call, and about a call's tab in the background.

## The choice

macOS can record one app's sound, not one tab's. The choices were to record only while Meet was the only tab playing sound, to record the whole browser, or to use the microphone only. The owner chose the whole browser, with a yes for every call.

The offer says so before anyone accepts: sound from every tab in that browser is recorded, not only Meet, until the call ends, and another call in that browser can keep it going. The menu item says **Record All Browser Sound During Call**. While it runs, the menu bar shows **Notes**, the menu says **Recording all browser sound**, and **Stop Meeting Notes** ends it. The review says other tabs or another call may be in it.

## Consent

Meet has only Off and Ask. No setting and no earlier yes starts browser sound. An offer nobody answers expires after 25 seconds. Then no browser sound is recorded and no notes are made, while Recall's normal microphone recording goes on. Accepting covers the browser that call is in, until that call ends.

Browser sound uses an approval for that browser alone. It is renewed about once a second, and the privacy checks run each time. A pause, a lock or **Stop Meeting Notes** throws away the unsaved sound. Deleting history, in the app or with `recall delete`, does too, along with a clip that is still being saved. It also ends the notes and forgets their review. A call that ends keeps sound only up to the last time it was confirmed.

## Staying with the call

Recall looks at the browser about once a second, beside the regular call check. It remembers the call's window, room code, page title and, if it can be read, the **Leave call** button. A yes, a **Skip** or a **Stop** still belongs to one room.

| What Recall sees | What happens |
|---|---|
| Only this room is in front, with its button | Goes on |
| Another tab is in front, but a different tab with the call's title or room code is still there, and no other room is in front | Goes on |
| The room is in front, but the button it had is gone on two looks | Ends |
| The tab went to another page, or was closed | Ends |
| This room and another room are both in front | Goes on only if just this one has the button |
| Only another room is in front, even its lobby | Ends, and that room gets its own offer |
| Recall can't read the browser's windows for 6 seconds | Ends |
| Recall can't read the page's address, but a tab still has the call's title or room | Goes on, with no time limit |
| The browser lets go of the microphone, quits or, in Chrome, loses its connection | Ends at the next check |

The titles and address stay in memory and are never saved or logged by this check.

## Private windows, blocked sites and hidden browsers

Browser sound follows the rules all system sound has. The existing privacy check runs before any sound is released, about every 2 seconds and when a window changes. If it finds a private window or a blocked site in front in that browser, or a window it can't read, the browser's sound stops for the rest of the call and the notes go on with the microphone. The review says the sound stopped, so other people may be missing. A person who chose to record private windows has chosen that here too. The same finding in Safari also stops it for a call in Chrome, because Recall can't tie Safari's sound to Safari alone. The sound does not start again when the private window closes, because Recall would have to guess when that is safe.

If the browser or Meet's site is excluded or hidden from AI apps, no page is read and there is no offer. The hidden list is read again before each renewal, about once a second. If it can't be read, that counts as hidden.

Someone can also hide the browser or Meet during a call. This counts from the first check after the yes, even if no sound has started yet. Recall sees a hide only at a check, about once a second, so hiding and showing again between two checks can be missed. Once Recall sees it, the sound stops at once and stays off for the rest of that call, the part that is not saved yet is thrown away, no page is read any more, and the notes go on with the microphone. Without the page, Recall can't tell which room it is. So these notes have no patience for a gap. They end at the first check, about once a second, where the browser does not use the microphone, uses it through another process or, in Chrome, has no connection. Leaving one call and joining another is expected to take longer than that, because the page has to load, and in Chrome the new call has to connect. Nobody has measured it, and Safari gives no connection signal. If someone switches faster than that, the microphone notes go on into the second call until it ends, or until **Stop Meeting Notes**. The browser's sound stays off. If the browser is shown again, Recall looks at the same page again, and another room ends the notes.

## When nobody else was heard

If macOS doesn't count a tab's sound as the browser's, or the browser stayed silent, only the microphone is recorded. The review checks whether any system sound was saved during the call. If none was, it says no sound from the browser was recorded, so other people may be missing. The copied meeting context says the same.

Recall says this only in the review. During the call, silence can simply mean nobody has spoken yet, so the menu doesn't guess and the notes go on. Sound without speech isn't saved, so a call with only music also gets the warning. One saved clip, even from another tab, is enough to remove it. If the only browser sound is in a clip that is still being saved, the warning can show until **Refresh**. If browser sound also stopped partway, or the end may be missing, the review says that too.

## Limits

No real Meet call has been tried. The checks use generated pages and scripted signals.

In Chrome, an offer can come before or without a live Meet call: if Meet opens its connection while someone waits in the lobby, or if another tab is on a call while Meet's lobby or a finished Meet page is showing. Accepting that offer starts recording at once: the microphone notes and the sound of every tab in Chrome, including the other tab's call. It goes on until one of the checks above ends it, or until **Stop Meeting Notes**. If the offer isn't accepted, no browser sound is recorded and no notes are made. Recall's normal microphone recording goes on either way.

Recall can see the address of the front tab in each window only, so a blocked or hidden site in a background tab can be heard. Finding a private window depends on reading window titles, which can miss one. If a second call is running in another tab of the same browser, Recall may not notice that Meet ended while its page stays open in the background, or in front if Chrome doesn't expose the page's buttons. Chrome gives one signal for all its calls, so Recall can't tell which one is still going unless the other is a Meet room in front. The sound then goes on until the second call ends. The same is true for microphone notes after the browser was hidden, if the second call began in another tab before the first one ended. A plain page title such as "Google Meet" is ignored, so with only that title the notes end when another tab comes to the front. If only an installed Chrome web app is excluded, its sound may still count as Chrome's. If Meet changes its page title while it is in the background, the notes can end early.
