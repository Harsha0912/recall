# Group similar search results faster on lists and pasted text

Deep keyword searches often encounter bullets or smart punctuation in otherwise plain text. A single bullet made grouping allocate and lowercase a second string and split it into words for every candidate, including those processed on earlier pages.

The plain-text path now accepts a UTF-8 scalar as a word boundary only for punctuation, separators and symbols whose properties cannot affect the words. It examines the scalar at its leading byte. Any remaining bytes of that same separator occur between words. Letters, numbers, combining forms and other ambiguous inputs still use the full string split. The majority vote counts bits in parallel. A tie still clears that bit.

This changes grouping cost only. No fingerprint is persisted. The page query still reads previous candidates, so late pages can still be slower. The tests compare word lists across Unicode scalar values and check the majority vote against a direct count. The opt-in panel measurement also prints a digest of the ordered times, snippets and fold counts for comparisons on generated data.
