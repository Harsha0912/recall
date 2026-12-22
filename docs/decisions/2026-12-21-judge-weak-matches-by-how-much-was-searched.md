# Judge weak matches by how much was searched

Search adds "No close match" when every result on the page is only a distant match by meaning. The limit for "distant" was one number per model, 0.6 and 0.25, and both were first estimates.

With the bigger model, the note appeared on good answers such as "flat that allows pets" (similarity 0.564), "we spent too much on advertising" (0.585) and "model is overfitting" (0.597). The best nonsense query in the same 40 passages reached 0.562.

## Why one number cannot work

The nearest of many unrelated moments is closer than the nearest of a few. In generated weeks cut down to different sizes, the best match for a question with no answer rose steadily with the number of moments. A limit that suits 20 moments misses most bad answers in a full week. One that suits a week warns about good answers in a short history, or whenever a search is limited to one app or one afternoon.

## The rule

- The limit grows with the number of vectors the search compared, after hidden apps and filters are left out. It stops growing at 20,000, just past the largest week measured.
- The words a result shares with the question count towards it, with the same small bonus that ranking uses. A result can be less similar and still not weak when it holds most of the words.

| Model | Up to 20 vectors | Each ten times more | 20,000 and up |
|---|---|---|---|
| bge-small-en-v1.5 | 0.558 | + 0.024 | 0.630 |
| potion-base-8M | 0.250 | + 0.012 | 0.286 |

The page rule is unchanged: one result with every word, or one result above the limit, means no note. Results are never hidden or reordered by this. `ask` uses the same limit to decide which related results may count as strong.

## What it changes

Real model vectors were computed outside Recall over generated weeks. Each pair is before and after. The table shows weeks the first fit did not use. The starting value for the bigger model was then lowered a little so the three answers above pass, and that choice did look at every week.

| Model | Moments searched | Good answer called weak | No answer, and no note |
|---|---|---|---|
| bigger | about 20 | 509 → 131 of 1,648 | 1 → 5 of 300 |
| bigger | about 100 | 287 → 83 of 1,466 | 2 → 7 of 300 |
| bigger | about 500 | 114 → 46 of 1,274 | 16 → 23 of 300 |
| bigger | about 2,500 | 44 → 29 of 1,094 | 35 → 18 of 300 |
| bigger | a whole week | 10 → 11 of 354 | 19 → 8 of 100 |
| smaller | about 20 | 208 → 175 of 1,295 | 30 → 30 of 240 |
| smaller | about 100 | 62 → 54 of 1,084 | 90 → 81 of 240 |
| smaller | about 500 | 13 → 19 of 907 | 135 → 115 of 240 |
| smaller | about 2,500 | 2 → 2 of 769 | 175 → 138 of 240 |
| smaller | a whole week | 0 → 1 of 244 | 62 → 51 of 80 |

Both kinds of mistake fall in total for both models. In a short history the bigger model misses a few more bad answers, in exchange for far fewer wrong warnings. With the smaller model at about 500 moments, six more good answers get the note.

## What it does not fix

- The smaller model cannot separate every case. It scores "model is overfitting" at 0.237 and the nonsense "qwpz vrrkl mmnt" at 0.274 in the same passages. Both stay wrong, as before.
- Two things that were never seen together look as close as a right answer, so they often get no note.
- Histories longer than a few weeks were not measured, which is why the limit stops growing.

`WeakMatchTests.swift` covers the rule with fixed similarities, so it runs everywhere. `liveWeakMatchNoteSplitsLabelledQuestionsFromNonsense` checks the real models and still needs a Mac that has them.
