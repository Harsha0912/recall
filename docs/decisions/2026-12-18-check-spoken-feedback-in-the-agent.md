# Let a tester check one remark before asking for a full review

A software tester who already has transcription running can ask a connected assistant “You got that?” The answer should be about the new remark. An earlier observation, a video on the computer and the question itself can all look like a match.

`get_transcript` accepts an optional boolean `micOnly`. When true, the default interval is the last two minutes. The query filters by microphone before the page limit, keeps speaker and timestamp pagination, and omits window information. Group and call selectors are refused in this mode because they infer intervals from wider history. Clients must retain the flag on every page. Without the flag, or with false, the existing tool behaves as before. The HTTP API is unchanged.

Speech processing can take longer than the default window. On a default check the server uses a fixed end time and returns it as `until`, including for an empty result. A later check for the same remark can reuse that value and the microphone filter without widening the time range to include newer speech. The default window uses a clock value rounded to the nearest millisecond. For custom starts, the server only suggests an absolute start if the value parses back to the same instant. The server stores no per-user cursor. An empty check reports an unknown recording state. A brief retry gives a nearby clip time to finish. It cannot guarantee recognition or compensate for a long model startup.

Microphone input alone cannot establish identity. It can capture other people and room audio. Recall cannot guarantee that a remark has been transcribed, that the speaker is the tester, or that the reported behavior appeared on screen. Agent guidance asks for a detail and time from the current pass, a bounded second read if evidence is missing, and an honest gap if that fails. A client can ignore guidance. The full review still requires the user to ask for it.

No wake word, permission, setting, recording change or new stored data is introduced. The connection already allows transcript access. Returned text still passes through the ordinary MCP redactor and can reach the client’s model provider.
