# A tab with sound keeps its window

Recall checks a browser window by matching its title in the window list with the one Accessibility gives. While any tab of a window plays sound, even one in the background, Chrome, Edge and Brave end the first title with 🔊: `Song 🔊` and `Song - Google Chrome`. The two didn't match, so Recall left the window out of the video and silenced all system sound for as long as it played.

## The rule

- When the two are compared, one space and 🔊 or 🔇 at the very end of the window list title may be missing. Everything else has to match as before.
- Only for Chrome, Edge and Brave, where the mark was seen. Installed web apps, beta versions and other browsers keep the old comparison.
- A match only lets Recall read the page. The address still has to be allowed, and a private window is still recognized by its Accessibility title.
- When sound starts or stops, the title changes, so no picture of that display is kept until the window has been checked again.
- Other marks, such as camera, microphone, tab sharing and picture in picture, are only added to the Accessibility title, after the page's title. Those already matched in English.

## Limits

- A blocked site that plays in a background tab is heard again when the tab in front is allowed, as the README says. While the titles didn't match, that sound was left out by accident, together with all other system sound. Pictures aren't affected.
- Two windows in the same place whose titles differ only by the mark can no longer be told apart. If their pages differ, or Accessibility lists only one of them, both are left out. Before, the quiet one was sometimes kept.
- With the video trial that keeps unread pages on this Mac only, an unread page with sound is now kept that way too.
- In some languages Chromium joins those words to the title in another way, for example with a colon or a no-break space, and in Simplified Chinese it puts the title in quotes. There a window can still be left out, as before.
- A private window whose marker Recall doesn't know in that language is recorded, as one without sound already is.
- If one browser window still can't be matched while its browser plays, all system sound stays silenced, as before.
