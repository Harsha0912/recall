# Open a moment with a picture of its own page

A search result and the moment it opens showed the picture nearest to the moment's first text read. After a quick page change that could be the page before, beside the new page's words.

- When a page opens, its first picture is often dropped until its title has been checked. Recall then asks for one, which can take a few seconds. See [Ask for the picture a still page missed](2026-12-22-ask-for-the-picture-a-still-page-missed.md).
- A picture belongs to the newest moment that starts at most 2 seconds after it. So the last picture of the old page can belong to the new page, and be nearer to its time than the new page's own.

## The rule

1. Take the display of the nearest picture, as before.
2. On that display, take the first picture from the moment's time to 5 seconds after it. Leave it out if the next moment on screen begins less than 10 seconds after the picture, unless this moment's text last changed at or after the picture. Moments that are hidden from AI apps, or whose text was deleted, count as the next moment too. Recordings of Recall's own windows don't.
3. If there is none left, or the next moment can't be looked up, take the nearest one, as before.

Search and the opened moment use the same function, `MomentDetailSnapshot.opening`. It only chooses among the pictures the moment already had. Nothing new is saved, so it works for older history too.

**Why 5 seconds:** that is usually enough for the first request. A later picture more often shows the same page scrolled further, so then the nearest one stays the better guess.

**Why 10 seconds:** a page can be in the picture before its text is read. By default text is read every 2 seconds, and about 10 seconds apart when nobody touches the Mac. Without this step the picture could be of the next page. When this moment's text changed later than the picture, the page was still or again in front, so the picture counts. The cost: the page before can still show when the next moment begins up to about 15 seconds after this one. The same page starts a new moment when its title or address changes, or when a long page is saved in parts.

**Not chosen:** the first picture after the moment on any display. With something moving on a second display, that would show the second display more often.

## What stays

- If the page's own picture came more than 5 seconds later, or never, or the next moment began soon after it, the page before can still show.
- New: if the page was scrolled within 5 seconds, the picture can show it scrolled, even when an earlier one fitted better.
- New: if another window opened within 5 seconds, its picture can still show in rare cases. The slider of the opened moment already reached it.
- With two displays, the picture can still come from the other one.
- The Timeline, `recall frame`, the search page in the browser and the pictures AI apps can ask for are unchanged. They show the screen at a time, not the page of one moment.
- If Recall records its own windows, a recording shows the picture Search or the opened moment now shows. It goes through the same check as before.

See `MomentDetailTests.swift`, `SearchPicturesTests.swift` and `PageTimesTests.swift`.
