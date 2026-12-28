# Check every search path against a plain one

Recall has several ways to answer the same search: a quick scan and a filtered one, a separate word search for unfinished words, a view that leaves out hidden apps, pages in Quick Search, and errors read in pages. A faster way has more than once answered differently from the one it replaced.

The tests build random histories with ties, copies, a clock that jumps back, several windows with one title, and deleted rows.

- **Which moments are found** by words, by meaning, in error pages and in all pages of Quick Search together is compared with an answer the test makes by reading every row or every stored vector.
- **The quick search for unfinished words** is compared with the slower one.
- **An AI app's results** are compared with the search service's: the same moments, order and labels. Every made-up word in a snippet must come from its own moment.
- **Hidden apps, sites and times.** The tests save, hide, index and ask in random order. No word that stands only in hidden records may be in the final text an AI app gets, whichever tool it uses, unless the question had it. Tools that take no question are also compared with a history that never had the hidden records, and so are the results `ask` finds.
- **Order** follows simple rules. Moments with every word come before those found only by meaning. A result that ranks higher among its own kind, screens or speech, comes before one that ranks lower. Of two pages of one length, the one with more matches comes first. Hiding a page leaves the others in their order.

These differences are allowed:

- **A page that seems to end before it starts,** because the clock went back, stays hidden from AI apps while anything is hidden. Its times can't be trusted.
- **Copies.** A view of a window without a new line about the word may come later or be counted as similar. Without any words, Quick Search also folds screens that look nearly the same, even from different windows. The order rules leave out windows with more than one page.
- **Newer moments first.** In Quick Search and for AI apps a newer moment may pass one that ranks higher. There the rule is that an older and worse match never passes a newer and better one. In Quick Search, while the last word is unfinished, moments with exactly that word come first, and the rule holds within each group. The rule doesn't hold when the whole search is one word: then a spoken line that says little else counts half, so an older one can pass it. The tests of this rule use searches of two words.
- **Longer lists.** They look at more candidates, so the pages of Quick Search are compared by what they hold together.
