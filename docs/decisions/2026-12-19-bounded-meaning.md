# Bound the number of owners retained during meaning search

Meaning search scans all eligible vectors. For a requested limit K, keep at most 2K distinct owners at a time, then rank them and keep the best K. The lowest retained result defines a cutoff. The cutoff can only improve as more chunks arrive.

A discarded owner may reenter with a better chunk. For equal scores, the greater owner ID wins. A later equal score for the same owner keeps the first chunk. The store still checks cancellation between pages and applies the same filters. Neither the embeddings nor the set of rows scanned changes.

This reduces temporary ranking storage for a large collection and a small requested page. It cannot speed up model inference. Long runs of tied or improving scores may require many reductions. Interleaved chunks, ties, malformed dimensions, nonfinite scores and page boundaries are compared with an all-owner reference.
