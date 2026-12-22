# Check an answer's screens by ID

Before `ask` replies, it reads its best 20 or more matches once more, so nothing that was deleted, changed or hidden in the meantime gets out.

It read each screen by its time. A screen can last a while, so that read starts at the oldest screen unless Recall knows how long the longest one lasted, and `recall mcp` never learns that. Every check went through all earlier screens, and the cost grew with the history.

It now reads each screen by its ID. The same rules for hidden apps and sites apply, and the text, app and time must still match, as before. Speech was already read through an index. No table, column, index or stored format changes.
