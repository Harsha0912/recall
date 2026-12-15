# Running indexer tests wait for the indexer to rest, not for the clock

RECAL-80. On PR 514, `theRunningIndexerSurvivesACrashingRowAndReportsTheFailedCount` failed with the status line still at "loading crashing-worker". Nothing was wrong with the indexer. `EmbeddingIndexer.start()` runs its loop in a `Task(priority: .background)`, and the tests that start it waited with `waitFor`, which gives up 60 seconds after it is called. CI runs about 2,100 tests in parallel, and a background task gets CPU time only once the busier tasks leave some. On that run the suite took 65 seconds. Even `onLowBatteryTheIndexerWaits`, whose first loop turn does nothing but set the status line, took 54 seconds. On main the same tests were among the slowest too: the crashing row test passed after 54 of the suite's 59 seconds. The test passed only when the rest of the suite finished within about a minute. One slower runner or a few more tests made it fail.

## What we chose

`EmbeddingIndexer` already takes the `sleep` it calls when it has nothing to do, when the battery is low, after an error and while the model fails to load. `IndexerRests` in the tests passes a `sleep` that signals each call before it sleeps. `rests.until { condition }` checks the condition, and if it does not hold yet, waits for the next rest and checks again. A rest is the loop's own signal that it has finished a turn, so a slow turn does not consume multiple attempts. The stream keeps one pending signal if the loop rests while the test checks the condition.

The wait gives up after `IndexerRests.patience` (10) rests without the condition, and records a test failure. `aBrokenWorkerMarksNothingAndBacksOffUntilAGoodRoundResetsIt` waits for its fourth rest by design. In every other test the condition holds by the second rest after the change it waits for:

- A round that embedded or failed rows never rests. The loop updates the status line after that round and rests only after the next, empty round. So at the first rest the crashing row is already marked and counted.
- A row added while the loop is running may miss the round that ends at the next rest. The round after that rest started after the row was added.
- A failed model load rests once with "waiting for the model", and the load that succeeds rests after its first count.

Rests do not happen faster on a busy machine, only later, so the limit does not depend on load.

The tests in this family all moved: the crashing row test, `theRunningIndexerCatchesUpInTheBackground`, `onLowBatteryTheIndexerWaits`, `theRunningIndexerFindsANewRowAfterManyIndexedOnes`, `theRunningIndexerReindexesAnOlderMomentWhoseTextChanged`, `theIndexerTriesTheModelAgainAfterAFailedLoad` and `aBrokenWorkerMarksNothingAndBacksOffUntilAGoodRoundResetsIt`.

## Why not raise the priority or the timeout

The indexer runs at background priority on purpose, so it never competes with capture. A longer `waitFor` would only move the edge: the suite keeps growing and runners vary.

## What it costs

Each wait also starts a 180-second timer. If the loop never rests, the timer closes the stream so the wait reports a failure. The test can then stop the indexer. A successful wait cancels the timer.

## Where to look

`Tests/RecallKitTests/IndexerRests.swift`, `EmbeddingIndexer.runLoop` and `loadModel` in `Sources/RecallKit/EmbeddingIndexer.swift`, and the tests above in `Tests/RecallKitTests/`.
