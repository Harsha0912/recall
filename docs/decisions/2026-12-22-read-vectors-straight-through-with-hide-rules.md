# Read vectors straight through for AI apps too

The straight scan was only used when nothing was hidden. AI apps search a view of the history with the hide rules applied. With any rule on, every search went back to the slow way: look up each moment, check the rules, then read its vector.

- **Now** the scan scores every vector, takes the best moments, and only then checks those against the hide rules. It uses the same check that already leaves out recordings of Recall's own windows. With hide rules on it always checks the best 1,300. A search that needs more than 300 candidates, which only `recall search` with a limit above 100 can ask for, goes the slow way from the start.
- **Same results.** If at least 300 of them may be shown, or there are no others, those are the ones the slow way would find, in the same order. If too few may be shown, the search starts again the slow way, which checks every moment.
- **Nothing hidden is returned.** The rules are the same SQL function as before, run in the same view. The text of each result is still read through that view, which checks the rules once more. Scores of hidden moments stay inside the search.
- **Search time says very little.** A search that has to start again takes longer. If that point moved with the limit an app asks for, the app could try many limits and count the hidden moments about a subject. So it's the same for every limit. From the restart, someone who times searches can learn, for each query, whether more than about 1,000 of the best 1,300 are hidden or are Recall's own windows, and no more than that.
- **Speech** has no hide rules, as before, so it always uses the straight scan when there's no speaker or time range.
- **Changes during a search.** The delete counter is checked after the rules, so a delete before that starts the search again. A moment deleted later is dropped when its text is read.
