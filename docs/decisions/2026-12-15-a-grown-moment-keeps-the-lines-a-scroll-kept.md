# A grown moment keeps the lines an earlier scroll kept

This fixes how the `DECISIONS.md` entry "2026-12-12: A scrolling window stays one moment and keeps the lines that scrolled away" is carried out. `MomentMerge.kind` compares the new screen with the last screen, not with the stored moment. Only a scrolled merge carried the lines that left the screen. A grown merge set the moment's text to the new screen, and the row was updated in place, so the lines an earlier scroll had kept were lost. In a chat, the question that scrolled away was lost as soon as the reply streamed in.

## What we chose

On a grown merge, `CapturePipeline` now carries the stored moment's lines that are not on the new screen, the same way a scrolled merge does, except the lines that were on the last screen. Those are the lines that grew into longer ones, so the shorter line is not kept twice. `MomentMerge.carry` takes those lines as `except`.

A grown merge that carries no lines works as before, with no cap. When carried lines push a grown merge past 20,000 characters, the new screen starts a new moment instead, like a scrolled merge. The old row keeps the carried lines, and nothing is cut.

## What it costs

The last screen is compared as captured, before redaction. A line that held a mask and then grew can stay once in its shorter, masked form. That keeps a little extra text and never keeps a secret.

## Where to look

- `Sources/RecallKit/CapturePipeline.swift`: `merged`
- `Sources/RecallKit/MomentMerge.swift`: `carry`
- `Tests/RecallKitTests/MomentMergeTests.swift`: `growthAfterAScrollKeepsTheLinesTheScrollKept`, `aReplyStreamingInAfterAScrollKeepsTheQuestionThatScrolledAway`, `aNewLineBelowAfterAScrollKeepsTheLineThatScrolledAway`, `anOrdinaryGrowthStoresTheGrownLineOnce` and `growthThatWouldPassTheCapWithKeptLinesStartsANewMoment`
