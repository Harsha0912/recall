# The day recap lists speech times and counts

`get_digest` and `GET /v1/digest` build a rule-based recap from the database. Speech segments with text count on each local day they overlap. The displayed times stay within that day.

## Grouping speech

A gap of at least five minutes after the latest end of the preceding segments starts a new group. This groups speech for display only. A group may include separate calls, media playback or other sounds transcribed as speech.

The recap shows the six groups with the most lines in time order and a count of any remaining groups. When several distinct speaker labels occur, it reports their count. Labels can change or repeat and do not identify people.

## What the recap includes

The query reads transcript rows but the recap omits their words and speaker names. Agents can use `get_transcript` to retrieve speech by segment start time. A segment that crosses midnight starts on the earlier day.
