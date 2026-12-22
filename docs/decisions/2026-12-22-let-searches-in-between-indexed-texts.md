# Let searches in between indexed texts

Searches and background indexing share one helper process, and it handles one text at a time. A call used to hold the helper for its whole list. A long screen can be split into dozens of texts, so a search that arrived after the first one waited for all the others.

Now a call takes a turn for each text. Turns are first come, first served, so a waiting search goes next, after at most the text that's already running and any calls that were waiting before it. The vectors and their order are the same.

Each turn starts by checking whether the call was cancelled. Without that, stopping the helper while indexing waited for its turn could start it again. It also means that if you type on while a search is still waiting for its turn, that search never reaches the helper. One that's already running still finishes.

Measured on five cloud Macs with generated text and the bigger model, on lists of 16 texts. Searches started at ten set moments, and this counts the seven that came before the old version had finished its list: 70 searches per version on each Mac.

| Wait for a search | Before | After |
|---|---:|---:|
| Middle | 273 to 305 ms | 19 to 24 ms |
| Longest | 465 to 611 ms | 33 to 41 ms |

With nothing being indexed, a search takes about 3 ms, as before.
