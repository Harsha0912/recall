# Making the talk real

You get a set of invented moments, each with what was on screen and a few short lines of speech. The speech is too tidy. Rewrite it as people really talk, and add four questions.

Read the moments in the `part-*.jsonl` files of the set you are given. For every moment whose `speech` is not empty, write one line of JSON into `talk-1.jsonl` to `talk-6.jsonl`, matching the part numbers:

| Field | Meaning |
| --- | --- |
| `id` | The moment's `id` |
| `speech` | The whole conversation, 150 to 260 words over 6 to 14 turns, each `{"who": ..., "text": ...}` with the same names as before |
| `questions` | Exactly four, with the fields `kind`, `q`, `answer`, `accept`, `needs` |

## The conversation

- Keep every fact from the old speech exactly. Never contradict the screen, the picture or an existing answer.
- Do not say aloud anything that would answer a question whose `needs` lacks `speech`, or one whose kind is `no answer`.
- People name the subject, come back to it, repeat a figure to be sure, wander off, hesitate and get interrupted. Some turns are long, some are one word.
- Speech to text is imperfect: now and then a wrong small word or a misheard name. Never damage the only mention of an answer.

## The four questions

| `kind` | `needs` | How |
| --- | --- | --- |
| `asked heard` | `["speech"]` | As the person would naturally ask days later about something that was only said |
| `asked seen` | `["screen"]` | The same, about something that was only on screen |
| `other heard` | `["speech"]` | About something only said, in words the conversation did not use |
| `other seen` | `["screen"]` | About something only on screen, in words the screen did not use |

- For the two `asked` kinds, do not avoid or copy the moment's words on purpose. Write what comes naturally.
- Make the heard and seen question of each pair equally hard.
- Use different facts from the moment's existing questions where you can. The answer must be certain, and no `lookalikes` line may answer it.
