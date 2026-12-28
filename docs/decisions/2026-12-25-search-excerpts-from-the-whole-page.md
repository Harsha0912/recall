# Search excerpts from the whole page

`search` for AI apps shortened the text before it masked it. Now it masks the whole page first, and so does the prompt hook. Text, title and address are each masked as a whole.

- **Nothing to mask:** the excerpt stays exactly as it was. Text saved under the current rules is already masked, so this is the usual case.
- **Something to mask:** the old excerpt is dropped and a new one is cut from the masked page, near the words that were found. It has no `**` marks. Words inside a mask don't count as found, and a phrase is only shown whole. A match by meaning has no such words, so the old excerpt's lines show the way.
- **Hidden stays hidden:** the new excerpt is compared with what was masked in the old one. If they share a longer word, or the short words or signs a masked piece begins with, it becomes `[REDACTED:snippet]`.
- **No place found, or the page masks differently with and without `**`:** `[REDACTED:snippet]`. The match keeps its rank, time, app and title.

A match that is deleted while the excerpts are made is left out.

A page with an opening private key line and no end is masked to its last line, so a match below it loses its excerpt.

After 2 seconds the remaining matches of a search go out as `[REDACTED:snippet]`. A single page can't be interrupted. The hook keeps its 300 ms. When they run out, it prints the hints with the excerpts it has finished. Before, it printed nothing. Right before it prints, it looks at the hide rules, the place of the history and its hits once more. If a rule or the place changed, or a hit was deleted, or the look fails or takes longer than 100 ms, it prints nothing. The history can be on a drive that is asleep, and the prompt must not wait for it.

This doesn't change what the rules recognize. A secret they miss on the whole page can still show in an excerpt, as before.

Rejected: masking only some lines around the match, because the name can stand further away. Cleaning the saved text, because that changes the history. Changing the search window, `recall search` or the local page, because they show the saved text on purpose.
