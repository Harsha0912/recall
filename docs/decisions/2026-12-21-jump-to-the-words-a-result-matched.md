# Mark the searched words in an opened result and jump to them on Return

Quick Search marks the matching words in each row. Opening a result used to drop them: the captured text started at the top of the page with nothing marked, so a match near the end of a long page meant reading for it.

An opened result now marks the same words in its captured text or transcript. For a screen result, **Go to match** in the header or Return scrolls to them. With more than one match, each press goes to the next one and wraps around.

The picture still comes first. We did not scroll on opening, because the picture is often what someone recognizes and a deep match would push it out of view.

`SearchMatches.swift` follows the rules of keyword search: split at the same characters as `SearchQuery.swift`, ignore case and accents, and let the last word match as a prefix. Every matching word is marked. Return stops only at passages of 12 words that hold the most different searched words, so a common word such as "the" does not add stops.

The costs are:

- A result found only by meaning has no marked words and no button, even if its text happens to hold one of the words.
- Ignoring accents is slightly looser here than in the index. It marks `Straße` for `strasse`, for example. That can add a mark but never adds a result.
- Jumping while Recall is still checking for a preview opens the picture area to its full height first, so a late picture does not push the match away.
- A match that is only in the window title or address has nothing to mark in the text.
- Transcripts mark the words but have no jump. They are short, and Return already belongs to the sound button there.
- The text up to the current match is laid out a second time, hidden, to find where to scroll. This keeps the captured text in one piece, so selecting and copying across paragraphs still works.

See `MatchedText.swift`, `MomentDetailModel.swift`, `SearchMatchesTests.swift` and `SearchMatchJumpTests.swift`.
