# Build starter questions from reading topics and work sessions

Starter questions (rank 31 in the feature ideas) give a first-week user a few short questions they could ask Claude about their own day. `StarterQuestions.make(clusters:sessions:)` in `Sources/RecallKit/StarterQuestions.swift` takes the `ReadingCluster` list from `ReadingRanker.rank` and the `WorkSession` list from `SessionSplitter.split` and returns at most three questions. It is pure: no storage, no clock and no UI. The menu that shows and copies them is a later change.

## What we chose

- Questions alternate between a reading topic and a work session, so a day with both gives a mix. Clusters keep the order the ranker gave them. Sessions go newest first, because the latest work is the one a person most likely wants to resume.
- A reading topic becomes "What did I find out about <label>?" and a session becomes "Where did I leave off on <name>?". Both are plain questions a recall tool can answer.
- Blank topics are skipped, and a topic that already made a question (ignoring case) is skipped, so the same words do not show twice.
- Every question is at most 80 characters. A long topic is cut at the last whole word that fits and ends with an ellipsis, so the question still reads as a question.
- No input gives no questions, so the menu can hide the section instead of showing filler.

## What it costs

- The wording is fixed English. Session names are three title words picked by weight, so some questions will read a little oddly, for example "Where did I leave off on recall menu tests?".
- The 80-character limit counts Swift characters, not display width.

## Where to look

- `Sources/RecallKit/StarterQuestions.swift`
- `Tests/RecallKitTests/StarterQuestionsTests.swift`
- `Sources/RecallKit/ReadingRanker.swift` and `Sources/RecallKit/SessionSplitter.swift` for the inputs
