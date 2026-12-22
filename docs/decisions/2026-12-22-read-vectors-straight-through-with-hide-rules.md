# Read vectors straight through for AI apps too

The straight scan was only used when nothing was hidden. AI apps search a view of the history with the hide rules applied. With any rule on, every search went back to the slow way: look up each moment, check the rules, then read its vector.

- **Now** the scan scores every vector, takes the best moments, and only then checks those against the hide rules. It uses the same check that already leaves out recordings of Recall's own windows, on four times as many as wanted, plus 100.
- **Same results.** If enough of them may be shown, those are the ones the slow way would find, in the same order. If too few may be shown, the search starts again the slow way, which checks every moment.
- **Nothing hidden is returned.** The rules are the same SQL function as before, run in the same view. The text of each result is still read through that view, which checks the rules once more. Scores of hidden moments stay inside the search.
- **Search time says a little.** A search that has to start again takes longer. Somebody who times many searches could guess that a lot is hidden about a subject, but not what, when or how much.
- **Speech** has no hide rules, as before, so it always uses the straight scan when there's no speaker or time range.
- **Changes during a search.** The delete counter is checked after the rules, so a delete before that starts the search again. A moment deleted later is dropped when its text is read.
