# A long window past the merge cap saves only its new lines

Harsha's Dec 12 to 13 export held 77.6 million characters of screen text in 18.6 hours, and only 2.4% of it was new lines. 96% came from one Codex chat window: a new moment of about 20,000 characters every 2.2 seconds, with a median of 0.4% new lines. Of the neighbouring moments of that window that did not merge, 82% failed only on `MomentMerge.maximumMergedCharacters`. A long chat is always over the cap, so each streamed line started a full copy of the window. That cost about 4 MB of text an hour and filled search and MCP results with near-copies.

This changes the last line of "2026-12-12: A scrolling window stays one moment and keeps the lines that scrolled away" in `DECISIONS.md`: "A merged moment stops growing at 20,000 characters, and the next screen then starts a new one."

## What we chose

When a merge would pass the cap and the screen has lines the last moment did not hold, `CapturePipeline` saves a new moment with only those lines, in screen order. The next screens of the same window add their new lines to it, so the cap now counts new lines. When that moment reaches 20,000 characters, another one starts the same way. A screen that is not a merge (another window, a gap of a minute, or under half of its lines shared) starts a full moment again, as before.

A new line is a line of the redacted screen that is neither in the last moment nor on the last screen. If a line grows in place, such as a reply streaming in, the grown line replaces the shorter one, so a reply is kept once and not once per capture. This uses the same rule as `MomentMerge.keepsEveryLine`.

A screen with nothing new no longer starts a full copy when the merge is over the cap. It updates the last moment's time, as a merge does.

## Privacy

The redactor still sees the whole screen. The new lines are picked from the redacted text, by whole lines, so a secret whose label is an old line and whose value is a new line is masked, and no mask is cut. Nothing is stored that the full moment would not have stored.

## What it costs

- A moment of new lines does not hold the whole screen. A video frame taken while it is current is linked to it, so `/v1/context` and the moment detail show the new lines for that frame, not everything on screen. The rest is in the earlier moments of the same window, which search still finds.
- Scrolling back up to lines that left the screen earlier in the same run saves them again as new lines, because only the last moment and the last screen are remembered.
- Lines are trimmed and empty lines dropped, as `MomentMerge.carry` already does for lines that scrolled away.

## Not chosen

- Raising the cap. A long chat outgrows any cap, and each update rewrites the whole moment in the search index.
- No cap. One moment would grow all day, and every update would reindex it.
- Comparing the unredacted screens. Redacting only the new lines would hide the label of a labelled secret from the redactor.

## Where to look

- `Sources/RecallKit/CapturePipeline.swift`, `Sources/RecallKit/MomentMerge.swift` (`newLines`, `extend`)
- `Tests/RecallKitTests/MomentMergeTests.swift`: `aLongChatStoresItsNewLinesInsteadOfTheWholeWindowAgain` (fails on the old code: 40 captures of a 25,000-character chat stored about a million characters in 40 moments, now about 28,000 in 2), `aReplyStreamingIntoALongChatKeepsOnlyItsLongestLine` and `newLinesOfALongChatAreRedactedWithTheWholeWindowInView`
