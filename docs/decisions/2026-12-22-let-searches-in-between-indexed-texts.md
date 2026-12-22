# Let searches in between indexed texts

Searches and background indexing share one helper process, and it handles one text at a time. A call used to hold the helper for its whole list. One screen can have up to 16 pieces, so a search that arrived after the first piece waited for all the others.

Now a call takes a turn for each text. Turns are first come, first served, so a waiting search goes next, after at most the text that's already running and any calls that were waiting before it. The vectors and their order are the same.

Each turn starts by checking whether the call was cancelled. Without that, stopping the helper while indexing waited for its turn could start it again. It also means a search you've typed past never reaches the helper.
