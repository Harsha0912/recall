# Writing a set of remembered moments

You invent one fictional person and what they saw and heard on their computer over many months. Later they half remember things and ask about them. Write what happened and what they would ask. Make both as true to life as you can.

## Files

Write JSON Lines, one moment per line, in files `part-1.jsonl` to `part-6.jsonl`, 12 moments each, 72 in all. Every line is one object:

| Field | Meaning |
| --- | --- |
| `id` | `m01` to `m72` |
| `area` | One or two words, such as `work`, `health`, `travel`, `school` |
| `app` | The program on screen, such as Mail, Safari, Slack, Notes, Zoom, Preview, Terminal |
| `title` | The window title |
| `url` | An address under `example.com`, or null |
| `screen` | 5 to 12 lines of text visible on screen, as an app would show them |
| `speech` | 3 to 8 turns heard around the same time. Each is `{"who": "me" or a first name, "text": "..."}`. An empty list if nobody spoke |
| `picture` | One or two sentences on what a screenshot shows that is NOT in `screen`, such as a chart's shape, a colour, a photo, a map or a drawing. Null if there is nothing |
| `lookalikes` | 3 lines from other days that share words with this moment but hold a different fact. Each is `{"where": "screen" or "speech", "text": "..."}` |
| `questions` | 5 questions, see below |

Each question is an object:

| Field | Meaning |
| --- | --- |
| `kind` | One of the kinds below |
| `q` | What the person types or asks an assistant |
| `answer` | The short correct answer. Null when there is none |
| `accept` | Other short wordings that are also correct |
| `needs` | Where the answer is: a list of `screen`, `speech`, `picture`. Empty when there is no answer |

## Kinds

Over the 72 moments use each kind about equally often, and vary them within a moment.

- `words`: two to four words that really appear in the moment
- `typo`: the same, with a natural misspelling
- `wrong detail`: mostly right words with one detail misremembered
- `other words`: a full question sharing almost no content words with the moment
- `vague`: how people really half remember, such as "that thing about the boiler man"
- `detail`: a precise question about a number, name, time or place
- `together`: needs two of screen, speech and picture combined
- `picture`: answered only by the picture
- `changed`: the moment corrects an earlier plan, and the question asks how things stand now. Put the earlier version in `lookalikes`
- `no answer`: sounds as if it belongs to this moment, but nothing in the history says it

## What makes it good

- 72 different facts. Do not reuse a fact, a name or a sentence pattern across moments.
- About half work, half private life. Mix long pages, chats, tables, code, forms and calls.
- In about half the moments, let speech, screen and picture each add something the others lack.
- Speech should sound spoken, with hesitations, half sentences and mishearings.
- Write questions as a different person would, days later, without looking at the text. Do not make them easy.
- Every answer must be certain from the moment alone, and no lookalike may also be a correct answer.
- Everything is invented. No real people, companies, addresses, passwords or card numbers.
