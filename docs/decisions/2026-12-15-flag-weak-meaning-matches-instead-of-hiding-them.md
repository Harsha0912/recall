# Flag weak meaning matches instead of hiding them

Meaning search always returns the nearest rows, however far they are. Plane RECAL-82 found that the MCP `search` tool answered `zxqvbn flurbleglorp` with an unrelated page in default (hybrid) and meaning mode, and nothing said the match was weak. Keyword mode correctly found nothing.

The search checks the page after combining, deduplicating and limiting results. A close match outside that page cannot suppress a warning. When every returned result came from meaning search alone and falls below the model's floor, the search adds this note:

```text
No close match. These are only the nearest by meaning and may be unrelated.
```

The results stay. The note travels the same way as the other search notes: `recall search` prints it, the REST answer has it in `note`, and the MCP tool keeps it in both the JSON preview and `format=lines`. The app's search panel shows it as written, instead of the "still indexing" text it shows for other notes in hybrid and meaning mode. A hybrid answer with any keyword hit gets no note, because a row that holds the query's words is not a guess.

## The floors

These floors were replaced on 2026-12-21, after they were measured. See [Judge weak matches by how much was searched](2026-12-21-judge-weak-matches-by-how-much-was-searched.md).

`MeaningSearch.weakMatchFloor(model:)` holds one cosine similarity per shipped model. Vectors are normalized, so the score is the dot product `MeaningSearch` already computes.

| Model | Floor | Why |
|---|---|---|
| potion-base-8M (light tier) | 0.25 | It averages fixed token vectors, so unrelated English text sits near 0 to 0.2 and a related pair is clearly higher. |
| bge-small-en-v1.5 (heavy tier) | 0.6 | BGE scores are bunched high: unrelated text often lands at 0.4 to 0.55 with the query prefix, and related pairs well above 0.6. |

Other model IDs, such as the tests' hashing engine, have no floor and never get the note.

These are first estimates from how the two model families are known to score, not measured on Recall's data. This container has no Mac and cannot download the models. That is why the rule only adds a note: a floor set too high marks a good match as weak, but never hides it. A floor that drops rows would need measured numbers first.

## How to check and tune them

`liveWeakMatchNoteSplitsLabelledQuestionsFromNonsense` in `Tests/RecallKitTests/LiveMeaningSearchTests.swift` runs on a Mac with the models on disk (`RECALL_LIVE_EMBEDDINGS=1 swift test --filter liveWeakMatch`). For both tiers it asks the 20 labelled questions and three nonsense queries in meaning mode. It expects no note on any labelled question and a note on every nonsense query, and names the queries that failed. If it fails, move that model's floor and run it again.

`WeakMatchTests.swift` covers the rule itself with the hashing engine under the bge model ID: a nonsense query gets the note in hybrid and meaning mode, a close meaning hit and a keyword hit do not, and keyword mode stays empty with no note.

## What it costs

- A hybrid answer that mixes keyword hits with weak meaning-only rows gets no note. The note is for the case RECAL-82 saw, where nothing in the answer is a real match.
- The floors are per model. A new model in the catalog needs its own floor, or it gets no note.
