# Check whether the active search model has any indexed content

Search only needs a yes or no answer to decide whether to display the empty-index note. Reading the complete indexing report also counts pending work, failures and distinct owners across the library. Stop after the first matching row in either embeddings table instead.

The check uses the active model and keeps the previous global scope, independent of the requested time range. A failed embedding marker or a different model cannot satisfy the check. Index diagnostics retain their full counts. The service still runs the check inside its normal error handling, without caching a result between searches.

A generated test checks the note with an empty index, a different model, a failure marker, multiple chunks on either source, and deletion of the last indexed item.
