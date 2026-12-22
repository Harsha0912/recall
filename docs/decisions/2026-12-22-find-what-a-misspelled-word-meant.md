# Find what a misspelled word meant

Keyword search needs every word as it was stored, so one wrong letter found nothing, and the rest was left to meaning search.

When fewer than three moments match, search now looks at each word that hardly appears in the history. If the search model doesn't know it as a word either, search tries every word one letter away: a letter missing, extra, wrong or swapped, and two words run together. Only words that are really in the history count. Common words, likely slips of the hand and words that appear beside the rest of the search win.

- Moments with the words as typed always come first.
- A word the search model knows is never changed, even if it isn't in the history. Without that rule, "road" became "read".
- A rare word that is in the history is only joined by one at least ten times as common.
- Hidden moments are left out of the check, so an AI app can't learn their words this way.
- The answer says which word it used.
- Phrase, keyword-only and meaning-only searches stay exact.

Nothing new is stored. The model's own word list comes from the files already on the Mac.
