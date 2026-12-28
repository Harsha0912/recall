# A timed hide starts three seconds early

December 23, 2026

A page gets its time when Recall starts to read it, and a picture that Recall asks for gets the time of the question. If someone hides the app while the read is still running, words from after the click could carry a time from before it. The rule looks only at that time.

**Now** a timed hide is saved with a start 3 seconds before the click. The end stays the same. Changing a running hide does the same for the start it adds. Ending a hide and Always don't reach back.

**Why 3 seconds.** After a page gets its time, Recall asks for the window's place, looks for the address for up to 0.2 seconds, and can go through a long page twice, 0.5 seconds each. Added up from the limits in the code, that is about 1.5 seconds with quick answers and about 3 when each answer takes 0.15 seconds. Nothing was timed. An answer may take up to 0.25 seconds, so a long page in a very slow browser can take about 4 seconds, and longer if questions fail and are asked again. If someone hides the app in the last moment of such a read, its last words can still be found. A picture that Recall asks for is refused after 0.15 seconds.

**Also hidden because of this**

- Text, pictures and pins of that app from those 3 seconds. A saved record counts as a whole: if its text last changed in those 3 seconds, all of it is hidden for good, even if the hide is taken away at once. Earlier records of the same page stay visible to AI apps, for example after a minute without changes or when a long page was saved in parts. So do pins made before those 3 seconds.
- Pictures from around that time when Recall can't tell which app they show. If a rule for Always or a website is on as well, also pictures from up to 10 minutes before a hidden page, if that page is the next one saved.
- Meeting notes leave out speech that overlaps those 3 seconds. They also leave out what was said while a hidden page was on record, so a page that last changed in those 3 seconds can take out speech from its whole time.

**The end stays open for words from a picture.** In a window with almost no text of its own, Recall reads the words from a picture and saves them at its next look, with the default setting about 2 seconds later, or more if reading is slow. If the hide ends in between, those words get a time after it, and AI apps can find them, also after the words are gone from the screen. That was so before this change. Closing it is a change of its own.

Nothing is deleted, and Quick Search still finds everything. `recall search` follows the hide, as before.

**Ruled out**

- Checking the rules again before each save. It needs the settings file at every save and does nothing for pictures.
- Giving a page the time its read ended. A page read across the end of a hide would then count as read after it.

Only the start in `aiHiddenIntervals` changes. The format stays, and hides saved earlier keep their start.

Code: `ShareFilter.setAppHide` in `AppHideDuration.swift`. Tests: `HideDuringAReadTests.swift`.
