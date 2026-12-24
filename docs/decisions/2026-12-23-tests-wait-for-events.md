# Tests wait for events, not for a short clock

Tests share one set of waits, in `Tests/RecallProcessTestSupport/Waiting.swift`, and `scripts/check-test-waits.sh` refuses the usual forms of new short ones.

## Why

Many tests gave up after 1 to 30 seconds, or slept for a fixed time and then checked. On a busy Mac the work took longer, and the test failed although Recall was right. Several of the old wait helpers also carried on quietly when their time ran out, so the failure showed up later, at a line that had nothing to do with it.

`waitUntil` has no limit to choose. It looks every 10 milliseconds, returns as soon as the condition is true, and throws after 180 seconds with the place and what it waited for. A test that passes does not take longer because of the higher limit.

A test for something that must not happen cannot wait for an event. `staysFalse` watches for 300 milliseconds. On a busy Mac it can miss a fault that comes late, but it cannot fail a correct app for being slow.

## What it costs

- Proving that a test fails without its fix would take three minutes for each wait. `RECALL_LONGEST_WAIT` can lower the limit for that, never raise it, and never below 60 seconds. A test must first pass with the fix at the same limit, or a busy Mac could fake the proof. Some made-up holds in tests use the same limit and get shorter with it.
- Each wait that really fails can take three minutes to say so. Several of them in one CI step can use up the time of that step. A test with its own time limit under three minutes stops at that limit first, without the text from `waitUntil`.
- Some tests still depend on a short clock, because it is in Recall's own code. The worst is `TimelineOpeningTests`: a key press counts for 0.35 seconds, and the test can't change that. The updater tests let real start and health limits run out, and one that really fails can take over three minutes.
- The check reads text, not Swift, so it misses things. Examples are a sleep with other lines between it and the check, a limit kept in a constant, and a wait written as a closure.
- It can also be wrong about a short time that is what the test is about. Such a line goes on the list, and the pull request says why.
- Two tests must act the moment a file appears or goes, and 10 milliseconds is too slow for them. `FilesBeforeScrubTests` and `SegmentCopyLifetimeTests` keep their own faster loop, with the same 180 seconds.
- The waits that were left are in `scripts/test-waits-known.txt`. The list names the file and the text of the line, not its number, so moving a line does not break it. For a sleep it also holds the check after it. Changing a listed line makes it count as new.
- An entry whose wait is gone only gives a note, so that branches which remove waits do not block each other. Until the list is updated, the same line could come back unnoticed.
