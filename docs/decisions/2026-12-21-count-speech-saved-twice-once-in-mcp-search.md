# Count speech saved twice once in MCP search

When a call plays through the speakers, the microphone can hear it too. The same sentence is then saved once from system audio and once from the microphone. MCP search returned both rows, so one sentence could take two of the five results an assistant asked for and push out a different moment.

MCP search now returns one row for speech saved twice. Two rows count as the same speech only when all of these hold:

- The words match, ignoring case, spacing and a comma, period, colon or semicolon at the end of a word, and there are at least four of them.
- They start within one second of each other.
- Their times overlap.

The stream and speaker label may differ. The result keeps the place of the higher ranked row. When one row is system audio and the other is from the microphone, it shows the system audio row, because the microphone copy is the likely echo and its label could put a caller's words under someone else's name. Otherwise it shows the higher ranked row. The next result takes the free place.

The same words at another time stay separate, even when the second row starts as the first one ends. A transcript row does not say why its words were repeated, so time is the only evidence used. This has costs. Each row is compared with the row being shown, so three or more overlapping copies can leave an extra result, or join rows that start up to two seconds apart. An echo that starts more than a second later, or that was transcribed with different words, still takes its own place. Two people who say the same four or more words within the same second show as one result. If you read a sentence aloud in time with a call, only the call's row shows.

Grouping runs after filters and ranking and before the limit. It changes no stored rows. `get_transcript` still lists both rows. A speaker, `since` or `until` filter that fits only one of the rows still finds that row. When both rows fit every filter, search shows one. The HTTP search, the command line, `ask` and Quick Search keep their own behavior. Quick Search already groups repeated speech from one stream and speaker at any time, which would hide a later moment from an assistant that sees only five results.

This narrows "Audio results are not compared" in the entry "2026-12-12: Search drops near-duplicate screen results" in `DECISIONS.md`.

See `groupSpeech` in `Sources/RecallKit/Diversify.swift` and `Tests/RecallServerTests/RepeatedSpeechSearchTests.swift`.
