# The day recap lists when people talked, not what they said

`get_digest` and `GET /v1/digest` build a recap by rules when no saved digest exists. Until now that recap had apps, windows and searches but no speech, so a day of calls looked empty of talk (Plane: RECAL-87, part 2).

The recap now has a `## Speech` section. Speech is split into stretches wherever nobody spoke for more than 10 minutes. The 6 stretches with the most lines are listed in time order, each as `HH:mm to HH:mm: N lines, K speakers`, then `and N more` if any were left out. A last line tells Claude to read a stretch with `get_transcript`.

## Why times and counts only

- What was said can be private, and the recap is meant to stay small. Claude can read a stretch it cares about with `get_transcript`, which is already redacted and paged.
- A rule-based recap can't pick topics or to-dos from speech without a model. The local-model digest (#253, #420) is where that belongs.

## Cost

- The query reads the day's transcript rows into memory, text included, though only times and speakers are used.
- Speaker counts use the diarization labels, which can be rough (RECAL-78).

Code: `Sources/RecallServer/DayRecap.swift` (`conversations`), `Sources/RecallServer/RecallQueries.swift` (`digest`). Tests: `Tests/RecallServerTests/DayRecapTests.swift`, `theRecapListsTheDaysAppsAndWindows` in `Tests/RecallServerTests/RESTEndpointTests.swift`.
