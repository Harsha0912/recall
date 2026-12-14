# Message evidence controls

Run from the repository root.

```sh
python3 -B -m unittest discover -s scripts -p test_mcp_message_evidence.py
python3 -B scripts/mcp_message_evidence.py tasks > tasks.jsonl
```

The task generator repeats ten synthetic record sets, including an empty day, for timeline answers and daily summaries. In each mode, assess the named thread at the requested instant. The independent action records are fictional controls. Recall does not provide a send log. A current window or an old outgoing message alone cannot establish a new send.

Give only the generated tasks to the evaluator. Save independently annotated responses as `answers.jsonl`, one JSON object per task in any order. For example, `{"id":"timeline-0","retrieved":[0],"claims":{"open":0}}`. Use zero-based record indices. List the records retrieved and cite one record per affirmative claim. Use `null` as the citation for an unsupported assertion without evidence. Omit uncertain claims. An empty result supports no claims. Use `active` for claims of sustained activity and `decided` for a decision. A reviewer can annotate answers without supplying their text.

```sh
python3 -B scripts/mcp_message_evidence.py score < answers.jsonl
```

The scorer counts cases missing required records separately from unsupported action claims. A missing or wrong citation also makes a claim unsupported. Missing expected claims include uncited observations. Correct cases require all required records and exactly the supported claims. The command exits successfully only for ten correct cases per mode. The Python tests use the generated records to construct deterministic controls, then inject unsupported claims and missing evidence. This tests the grader. It does not measure model accuracy.

Run `swift test --filter messageEvidenceInInitializeTimelineAndStandup` separately. The test checks the guidance in actual initialization and standup responses, two synthetic timeline observations, a populated rules-based recap and an empty day. No client or model is required.
