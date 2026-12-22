# Open the linked moment on the search page

## What we chose

`recall ui --at <time>` used to open the search page with only the time filter set. The page then listed the windows from the last two hours and asked for a word to search. AI apps tell people to run this command to see a moment, so the link led to a different time.

The page now opens the moment itself: the screen, the saved text and what was said. Beside it are up to five windows from the 30 minutes either side. When there are more, the page keeps the closest five. The time filter is still set, so typing a word searches that hour.

An opened result with no picture near its time now shows its saved screen text. Pictures are deleted after 7 or 14 days and text after 90 by default, so most older results have text but no picture.

## What it costs

- Keyboard focus goes to the moment's heading instead of the search box. Pressing `/` or closing the moment moves it to the search box.
- A page opened with `--at` does not say that recording is paused. The plain page still does.
- Text is looked up at or just before the time. A link to 14:05 does not show text first saved at 14:05:20, but that window is usually in the list beside it. The list has one row per app or page address, so it can leave some out.
- When the nearest picture shows a different moment, the page shows two texts: one for the picture and one for the time you opened. Moving the slider can make them match.

Links, tickets, the MCP instructions and the server's endpoints did not change.

## Where to look

- `Sources/RecallServer/SearchPage/app.js`: `showMoment` and `placesNear`
- `Sources/RecallServer/SearchPage/scrubber.js`: `showSavedText`
- `scripts/search-page-moment.test.mjs`
