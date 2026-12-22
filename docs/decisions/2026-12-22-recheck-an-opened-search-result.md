# Recheck an opened search result

Search results stay in the panel while cleanup runs. Opening a screen result already looked for its saved row, but opening speech showed the text held by the list, even when that speech was gone. Transcript IDs can also be reused, so an ID alone does not prove it is the same speech.

## Decision

Opening a result looks up its row. Speech must match on ID, source, times and text. A changed speaker name still counts as the same speech, and so does speech whose audio has expired. If the row is gone, the detail view says "This moment is no longer available." and shows no text, picture or sound.

While a result is open, `MomentDetailModel.watch` repeats that lookup about every two seconds. It clears the whole view when the result is gone, removes rows from "Around this moment" when they are gone, and removes the picture beside speech when its screen, or its local-only recording, is gone.

Copying a result, showing its small picture in the list and opening the timeline around it use the same match, so a reused ID is never treated as the old speech.

## Consequences

- An open result can stay on screen for about two seconds after it is deleted.
- If a lookup fails while a result is open, the view keeps what it has and tries again. A local-only picture is the exception: if it cannot be confirmed, it is removed.
- Text that someone already copied is not taken back from the clipboard.
- A timeline, of one result or several, checks its rows when it opens. This change does not add a repeated check there, so its text can stay until it closes.

Tests: `MomentDetailTests.swift` and `OpenDetailPictureTests.swift`.
