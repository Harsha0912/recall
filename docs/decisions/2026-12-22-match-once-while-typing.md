# Match once while typing

While you type, the last word matches everything that starts with those letters. That search used to match twice: first to rank every screen, then again to build the excerpts for the ones shown.

Now it reads matches from best to worst and stops once it has enough, so excerpts are only built for those. It keeps reading while matches are equally good, then puts those newest first, so the results and their order are the same.

Many screens can be equally good, for example when a page was saved again and again. If more than 200 beyond the limit tie, it uses the old query, which gives the same results.

Searches with an app, date or word filter, and searches for whole words, keep their query. With a filter, reading in ranked order took 52% to 75% longer, because it scores every match before filtering.
