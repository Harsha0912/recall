# Real matches first in Quick Search

Someone who searches for one word wants the moments with that word. Quick Search also finds longer words that start with it, because the last word may be unfinished, and moments that are only close in meaning.

- **Moments with the word itself come first,** then those with a longer word, then those found only by meaning. While no moment has the word itself, longer words come up as before. When the unfinished word is a word of its own, such as `art` on the way to `article`, longer words come after it until the next letter.
- **Not for a last word that isn't looked up.** A search of more than 64 words only looks for the longest ones. When the last word isn't among them, moments with it don't come first, because the others were never asked for it.
- **When too many moments match to look at all of them,** a second search looks for the word itself, but only if the first one found few.
- **Near-identical windows found only by meaning are shown once.** A window counts as identical when it's the same window and at least 90% of the lines in the two together are the same as in the one that matches best. The newest of them is shown in its place and the others go to the end of the list, so nothing becomes impossible to find. The better match stays in place when it has a line with a searched word that the newer one doesn't have, or when both have the same such lines.
- **What it can cost:** when the answer is in the few lines that differ, the window with the answer can go to the end of the list, even if it has a searched word.
- **Why 90%:** at 85% and less, made-up questions lost right answers, because the window that was moved back had the line that mattered.
- There is no limit on how weak a match by meaning may be. The one we tried didn't tell weak ones apart.
- AI apps, `ask` and the `recall` command don't change.
