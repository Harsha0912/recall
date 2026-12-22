# Match a spoken remark to the text and picture of its own moment

Someone says something while pointing at the screen. Later an AI app should find the words, the text on screen then, and the picture from that same time. Three things got in the way.

- `get_transcript`, `get_timeline` and `search` cut times to the whole second. A remark that began 0.35 s after a screen change was reported as beginning before it. Passing that time to `get_screen_image` could return the previous screen.
- A second display recorded within an hour made every picture unavailable.
- A refusal gave no reason that an app could act on.

## Times

The JSON replies of those three tools now give `startedAt` and `endedAt` to the millisecond, rounded up as in `2026-12-19-screen-image-lookup-time.md`. A time on a whole second looks as before. `nextSince` and `nextUntil` stay on whole seconds, because pages are cut there. The HTTP API and the text formats are unchanged. `ask` already gave milliseconds.

The image tool tells the app to pass a line's `startedAt` unchanged as `at`, to ask again at `endedAt` when the screen may have changed, and to read the text on screen with `get_timeline` between the two.

A picture more than 2 seconds older than the requested time is marked `stale`. Five seconds is still the limit.

## Several displays

One request still shares one display. When more than one display has an eligible picture and the request names none, the reply is `choose_display` with the list, and nothing is shared. The app asks again with `display`. This also holds for intervals, which used to follow whichever display came first.

The old rule refused both displays because a saved moment does not say which display its window was on. The capture record now names the apps the stream could show for each picture, on each display, and every one is checked against excluded and hidden apps. The checks on the app in front, hidden sites, private windows and away time are unchanged and apply to every display.

Pictures from several displays are shared only if private windows were not being recorded. The recorder therefore notes, each time capture starts, since when it has recorded with that setting off (`PrivateWindowNote`, one time in a small file in the data folder). Starting with the setting on removes the note first, and if it can't be removed no video is recorded. With no note, for a picture from before it, or while the setting is on, a second display recorded within an hour refuses the picture, as before. So turning the setting off does not open what was recorded while it was on. Restoring a backup also removes the note. How history is stored does not change.

A display whose picture is held back is not listed and not mentioned. Asking for it by number gives the same reply as a number that never existed.

Recall does not store which display the front window was on, so it cannot say which one the person meant. Every picture reply says so, and says another display's picture may be missing or withheld, whether or not one is. Knowing would need a new stored field.

## Reasons

Every refusal has a `reason`.

| Reason | Meaning |
|---|---|
| `no_shareable_image` | None was saved then, it is not saved yet, or a rule keeps it back. The reply never says which. |
| `not_ready` | Locked, access changed, another request is waiting for review, or too many requests. This is decided before any lookup of the time asked for. In review mode it can show that another app's request found a picture, not which one or when. |
| `time_in_future` | The time is ahead of this Mac's clock. |
| `request_ended` | An earlier request was declined, expired, delivered or can no longer be shared. |

Missing, hidden and deleted pictures give the same bytes. The person at the Mac still sees a local hint under AI Apps.

## Limits

- Within 2 seconds of a change of app, a picture is refused, because the app in front is not certain.
- In review mode, `choose_display` tells the app, before anyone reviews, that at least two displays have a picture for that time.
- With two displays, one remark can take three requests. The limit is 6 a minute.
- Sound is not shared. The exact start and end of each line are what a later sound request would need.

Tests: `Tests/RecallServerTests/SameMomentTests.swift`, on generated recordings, over the local connection and over the remote one with its real pairing and authorization.
