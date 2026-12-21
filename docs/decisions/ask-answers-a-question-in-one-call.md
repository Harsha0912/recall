# ask answers a question in one call

An assistant can pass the user's question to `ask` exactly as it was said. A raw question sent to `search` usually matches nothing, because keyword search requires every word, so the assistant had to write its own query first. `bench/ask.md` compares the two on the public search-day fixture.

`ask` reads the question first. Quoted words stay exact, identifiers stay whole, question words are dropped and simple word endings become prefixes. Time words such as "yesterday", "on Friday" or "at 3pm" are read in the Mac's time zone with daylight saving handled by the calendar. They rank results; they never filter them. Only `since`, `until`, `app` and `kind` filter. Negation, "who" and decision words are reported back in `read`.

Retrieval stays on the existing encrypted index and sharing filter. It tries the quoted phrases, then all words, then all but one word, then single words when nothing covers half the question, with at most 20 index lookups. Meaning search joins only when a model is ready. There is no reranker, hosted service, history training or new permission.

Every item says why it matched. Items that share only some words are marked weak, and the reply is weak when the best item is. Proposal, decision, correction and declined labels come from the captured words, not from confirmed status, and `history` lists labelled items oldest first.

Before replying, `ask` reads the sharing settings again and checks every returned row and every counted repeat against the current database. Rows deleted, changed or hidden during the call are left out and counted. A deletion after that final check is not reflected in a reply already on its way.

Suggested next calls stay inside the asked time range, kind and app. A step that cannot keep those limits is left out. With `evidence=auto` and a request to see or replay something, the reply carries a bounded `selection` of strong moments for a separately owned visual step. It never fetches or names an image tool. `evidence=text` never adds it.

Replies stay under 16 KB, snippets under 480 UTF-8 bytes and labels under 120. These are offline fixture results, not a live run.
