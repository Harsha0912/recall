import Foundation
import RecallKit
import RecallScreen
import RecallStorage
import Testing

@Test func textThatKeepsGrowingUpdatesOneMoment() throws {
    let (pipeline, store) = try makePipeline([
        makeSnapshot("Question\nThe answer is", at: 0),
        makeSnapshot("Question\nThe answer is forty", at: 2),
        makeSnapshot("Question\nThe answer is forty two\nCopy", at: 4),
    ])

    let first = try pipeline.captureOnce()
    let second = try pipeline.captureOnce()
    let third = try pipeline.captureOnce()

    guard case .saved(let saved) = first, case .updated = second, case .updated(let last) = third
    else {
        Issue.record("expected saved, updated, updated; got \(first), \(second), \(third)")
        return
    }
    #expect(last.id == saved.id)
    #expect(last.timestamp == saved.timestamp)
    #expect(last.updatedAt == Date(timeIntervalSince1970: 4))
    #expect(try store.count() == 1)
    #expect(try store.search("two").first?.moment.text == "Question\nThe answer is forty two\nCopy")
}

@Test func linesThatScrolledAwayStartANewMoment() throws {
    let (pipeline, store) = try makePipeline([
        makeSnapshot("line one\nline two\nline three", at: 0),
        makeSnapshot("line three\nline four\nline five", at: 2),
    ])

    try pipeline.captureOnce()
    #expect(try pipeline.captureOnce() != .unchanged)

    #expect(try store.count() == 2)
    #expect(try store.search("one").count == 1)
}

@Test func growthAfterAMinuteStartsANewMoment() throws {
    let (pipeline, store) = try makePipeline([
        makeSnapshot("draft", at: 0),
        makeSnapshot("draft continues", at: 61),
    ])

    try pipeline.captureOnce()
    try pipeline.captureOnce()

    #expect(try store.count() == 2)
}

@Test func growthInAnotherWindowStartsANewMoment() throws {
    let (pipeline, store) = try makePipeline([
        makeSnapshot("draft", title: "Note A", at: 0),
        makeSnapshot("draft continues", title: "Note B", at: 2),
    ])

    try pipeline.captureOnce()
    try pipeline.captureOnce()

    #expect(try store.count() == 2)
}

@Test func lineThatScrolledAwayIsNotTakenForAGrownLine() throws {
    let (pipeline, store) = try makePipeline([
        makeSnapshot("Hi\nHistory of Rome", at: 0),
        makeSnapshot("History of Rome", at: 2),
    ])

    try pipeline.captureOnce()
    try pipeline.captureOnce()

    #expect(try store.count() == 1)
    #expect(try store.search("Hi").first?.moment.text == "History of Rome\nHi")
}

@Test func aScrollingChatStaysOneMomentAndKeepsEveryLine() throws {
    let (pipeline, store) = try makePipeline([
        makeSnapshot("ask alpha\nreply alpha\nask bravo", at: 0),
        makeSnapshot("reply alpha\nask bravo\nreply bravo", at: 10),
        makeSnapshot("ask bravo\nreply bravo\nask charlie", at: 20),
    ])

    try pipeline.captureOnce()
    try pipeline.captureOnce()
    let third = try pipeline.captureOnce()

    guard case .updated(let moment) = third else {
        Issue.record("expected an update, got \(third)")
        return
    }
    #expect(try store.count() == 1)
    #expect(
        moment.text == "ask bravo\nreply bravo\nask charlie\nreply alpha\nask alpha"
    )
    #expect(try store.search("alpha charlie").count == 1)
}

@Test func growthAfterAScrollKeepsTheLinesTheScrollKept() throws {
    let (pipeline, store) = try makePipeline([
        makeSnapshot("a\nb\nc", at: 0),
        makeSnapshot("b\nc\nd", at: 2),
        makeSnapshot("b\nc\nd\ne", at: 4),
    ])

    try pipeline.captureOnce()
    try pipeline.captureOnce()
    let third = try pipeline.captureOnce()

    guard case .updated(let moment) = third else {
        Issue.record("expected an update, got \(third)")
        return
    }
    #expect(try store.count() == 1)
    #expect(moment.text == "b\nc\nd\ne\na")
}

@Test func aReplyStreamingInAfterAScrollKeepsTheQuestionThatScrolledAway() throws {
    let (pipeline, store) = try makePipeline([
        makeSnapshot("ask alpha\nreply alpha\nask bravo", at: 0),
        makeSnapshot("reply alpha\nask bravo\nreply bravo", at: 10),
        makeSnapshot("reply alpha\nask bravo\nreply bravo continues", at: 12),
    ])

    try pipeline.captureOnce()
    try pipeline.captureOnce()
    let third = try pipeline.captureOnce()

    guard case .updated(let moment) = third else {
        Issue.record("expected an update, got \(third)")
        return
    }
    #expect(try store.count() == 1)
    #expect(moment.text == "reply alpha\nask bravo\nreply bravo continues\nask alpha")
    #expect(try store.search("ask alpha").count == 1)
}

@Test func aNewLineBelowAfterAScrollKeepsTheLineThatScrolledAway() throws {
    let (pipeline, store) = try makePipeline([
        makeSnapshot("Hi\nHistory of Rome", at: 0),
        makeSnapshot("History of Rome", at: 2),
        makeSnapshot("History of Rome\nHistory of Greece", at: 4),
    ])

    try pipeline.captureOnce()
    try pipeline.captureOnce()
    try pipeline.captureOnce()

    #expect(try store.count() == 1)
    #expect(
        try store.search("Hi").first?.moment.text == "History of Rome\nHistory of Greece\nHi"
    )
}

@Test func anOrdinaryGrowthStoresTheGrownLineOnce() throws {
    let (pipeline, store) = try makePipeline([
        makeSnapshot("Question\nThe answer", at: 0),
        makeSnapshot("Question\nThe answer is", at: 2),
        makeSnapshot("Question\nThe answer is forty two", at: 4),
    ])

    try pipeline.captureOnce()
    try pipeline.captureOnce()
    let third = try pipeline.captureOnce()

    guard case .updated(let moment) = third else {
        Issue.record("expected an update, got \(third)")
        return
    }
    #expect(try store.count() == 1)
    #expect(moment.text == "Question\nThe answer is forty two")
}

@Test func growthThatWouldPassTheCapWithKeptLinesStartsANewMoment() throws {
    let kept = "keep " + Array(repeating: "alpha", count: 2_000).joined(separator: " ")
    let added = Array(repeating: "bravo", count: 2_000).joined(separator: " ")
    let (pipeline, store) = try makePipeline([
        makeSnapshot("\(kept)\nb\nc", at: 0),
        makeSnapshot("b\nc\nd", at: 2),
        makeSnapshot("b\nc\nd\n\(added)", at: 4),
    ])

    try pipeline.captureOnce()
    #expect(try pipeline.captureOnce() != .unchanged)
    let third = try pipeline.captureOnce()

    guard case .saved(let moment) = third else {
        Issue.record("expected a new moment, got \(third)")
        return
    }
    #expect(moment.text == "b\nc\nd\n\(added)")
    #expect(try store.count() == 2)
    #expect(try store.search("keep").first?.moment.text == "b\nc\nd\n\(kept)")
}

@Test func aMostlyNewScreenInTheSameWindowStartsANewMoment() throws {
    let (pipeline, store) = try makePipeline([
        makeSnapshot("one\ntwo\nthree", at: 0),
        makeSnapshot("three\nfour\nfive\nsix", at: 2),
    ])

    try pipeline.captureOnce()
    try pipeline.captureOnce()

    #expect(try store.count() == 2)
}

@Test func lineThatScrolledAwayIsNotTakenForANewLineBelow() throws {
    let (pipeline, store) = try makePipeline([
        makeSnapshot("Hi\nHistory of Rome", at: 0),
        makeSnapshot("History of Rome\nHistory of Greece", at: 2),
    ])

    try pipeline.captureOnce()
    try pipeline.captureOnce()

    #expect(try store.count() == 1)
    #expect(
        try store.search("Hi").first?.moment.text == "History of Rome\nHistory of Greece\nHi"
    )
}

private func makeHoldingPipeline(_ snapshots: [ScreenSnapshot]) throws -> (
    CapturePipeline, MomentStore
) {
    let (_, store) = try makePipeline([])
    let pipeline = CapturePipeline(
        provider: FakeSnapshotProvider(snapshots),
        store: store,
        exclusions: .defaults,
        shortestUpdateGap: 30
    )
    return (pipeline, store)
}

@Test func growthIsHeldUntilTheUpdateGapPasses() throws {
    let (pipeline, store) = try makeHoldingPipeline([
        makeSnapshot("Question\nThe answer is", at: 0),
        makeSnapshot("Question\nThe answer is forty", at: 2),
        makeSnapshot("Question\nThe answer is forty two", at: 4),
        makeSnapshot("Question\nThe answer is forty two\nCopy", at: 32),
    ])

    guard case .saved = try pipeline.captureOnce() else {
        Issue.record("expected the first capture to save")
        return
    }
    #expect(try pipeline.captureOnce() == .held)
    #expect(try pipeline.captureOnce() == .held)
    #expect(try store.search("forty").isEmpty)
    guard case .updated(let last) = try pipeline.captureOnce() else {
        Issue.record("expected the capture after the gap to update")
        return
    }
    #expect(last.text == "Question\nThe answer is forty two\nCopy")
    #expect(try store.count() == 1)
}

@Test func heldGrowthIsSavedBeforeAnotherWindowStartsAMoment() throws {
    let (pipeline, store) = try makeHoldingPipeline([
        makeSnapshot("draft", title: "Note A", at: 0),
        makeSnapshot("draft continues", title: "Note A", at: 2),
        makeSnapshot("something else", title: "Note B", at: 4),
    ])

    try pipeline.captureOnce()
    #expect(try pipeline.captureOnce() == .held)
    try pipeline.captureOnce()

    #expect(try store.count() == 2)
    #expect(try store.search("continues").first?.moment.text == "draft continues")
}

@Test func forgettingTheLastSavedDropsHeldGrowth() throws {
    let (pipeline, store) = try makeHoldingPipeline([
        makeSnapshot("draft", title: "Note A", at: 0),
        makeSnapshot("draft continues", title: "Note A", at: 2),
        makeSnapshot("something else", title: "Note B", at: 4),
    ])

    try pipeline.captureOnce()
    #expect(try pipeline.captureOnce() == .held)
    pipeline.forgetLastSaved()
    try pipeline.captureOnce()

    #expect(try store.count() == 2)
    #expect(try store.search("continues").isEmpty)
}

@Test func aHeldLineIsKeptWhenTheNextCaptureDropsIt() throws {
    let (pipeline, store) = try makeHoldingPipeline([
        makeSnapshot("Notes", at: 0),
        makeSnapshot("Notes\nreset link sent to bob", at: 2),
        makeSnapshot("Notes\nmeeting at 3", at: 4),
    ])

    try pipeline.captureOnce()
    #expect(try pipeline.captureOnce() == .held)
    try pipeline.captureOnce()

    #expect(try store.search("bob").count == 1)
    #expect(try store.search("meeting").count == 1)
}

@Test func aSecretInAHeldCaptureStaysMaskedAfterItsLabelScrollsOff() throws {
    let value = "Q7mZ2pX9vL3kR8tW1yB6nC4d"
    let (pipeline, store) = try makeHoldingPipeline([
        makeSnapshot("Settings", at: 0),
        makeSnapshot("Settings\napi_key:\n\(value)\nRegion", at: 2),
        makeSnapshot("Settings\n\(value)\nRegion\nSave", at: 4),
        makeSnapshot("Settings\n\(value)\nRegion\nSave\nCancel", at: 32),
    ])

    for _ in 0..<4 {
        try pipeline.captureOnce()
    }

    let texts = try store.search("Settings").map { $0.moment.text }
    #expect(!texts.isEmpty)
    #expect(texts.allSatisfy { !$0.contains(value) })
}

@Test func revertingToTheSavedTextDoesNotLoseTheIntermediateGrowth() throws {
    let (pipeline, store) = try makeHoldingPipeline([
        makeSnapshot("draft", at: 0),
        makeSnapshot("draft continues", at: 2),
        makeSnapshot("draft", at: 4),
    ])

    try pipeline.captureOnce()
    #expect(try pipeline.captureOnce() == .held)
    try pipeline.captureOnce()

    #expect(try store.search("continues").count == 1)
    #expect(try store.count() == 2)
}

@Test func aSteadyScreenFlushesTheLastChangeAtTheDeadline() throws {
    let (pipeline, store) = try makeHoldingPipeline([
        makeSnapshot("draft", at: 0),
        makeSnapshot("draft continues", at: 2),
        makeSnapshot("draft continues", at: 29),
        makeSnapshot("draft continues", at: 30),
    ])

    try pipeline.captureOnce()
    #expect(try pipeline.captureOnce() == .held)
    #expect(try pipeline.captureOnce() == .held)
    #expect(try store.search("continues").isEmpty)
    try pipeline.captureOnce()
    let row = try #require(try store.search("continues").first?.moment)
    #expect(row.updatedAt == Date(timeIntervalSince1970: 2))
}

@Test func anExcludedWindowEndsThePreviousUpdateWithoutSavingExcludedText() throws {
    let (pipeline, store) = try makeHoldingPipeline([
        makeSnapshot("draft", at: 0),
        makeSnapshot("draft continues", at: 2),
        makeSnapshot("sensitive", bundleID: "com.1password.1password", at: 4),
        makeSnapshot("draft again", at: 6),
    ])

    try pipeline.captureOnce()
    #expect(try pipeline.captureOnce() == .held)
    #expect(
        try pipeline.captureOnce() == .excluded(.blockedApp(bundleID: "com.1password.1password"))
    )
    #expect(try store.search("continues").count == 1)
    try pipeline.captureOnce()
    #expect(try store.search("sensitive").isEmpty)
    #expect(try store.search("again").count == 1)
}

@Test(arguments: [true, false])
func aPendingUpdateCannotRecreateADeletedRowOrOverwriteItsReplacement(reuseID: Bool) throws {
    let (pipeline, store) = try makeHoldingPipeline([
        makeSnapshot("draft", at: 0),
        makeSnapshot("draft continues", at: 2),
    ])

    try pipeline.captureOnce()
    var original = try #require(try store.search("draft").first?.moment)
    #expect(try pipeline.captureOnce() == .held)
    _ = try store.deleteMoments(since: .distantPast)
    if reuseID {
        original.text = "replacement"
        try store.insert(original)
    }
    try pipeline.captureOnce()

    #expect(try store.search("continues").isEmpty)
    #expect(try store.search("replacement").count == (reuseID ? 1 : 0))
}

@Test(arguments: [true, false])
func pauseAndStopFinishOnlyAllowedRedactedText(stop: Bool) async throws {
    let (pipeline, store) = try makeHoldingPipeline([
        makeSnapshot("draft", at: 0),
        makeSnapshot("draft continues\npassword: hunter2", at: 2),
    ])
    let source = ScreenTextSource(pipeline: pipeline, interval: 2, isTrusted: { true })
    await source.tick()
    await source.tick()
    #expect(try store.search("continues").isEmpty)
    if stop {
        await source.stop()
    } else {
        await source.apply(RecordingState(paused: true))
    }
    let saved = try #require(try store.search("continues").first?.moment)
    #expect(!saved.text.contains("hunter2"))
    #expect(saved.updatedAt == Date(timeIntervalSince1970: 2))
}

@Test func aDiscardRequestWinsOverAPauseAndShutdown() async throws {
    let (pipeline, store) = try makeHoldingPipeline([
        makeSnapshot("draft", at: 0),
        makeSnapshot("draft continues", at: 2),
    ])
    let source = ScreenTextSource(pipeline: pipeline, interval: 2, isTrusted: { true })
    await source.tick()
    await source.tick()
    await source.apply(RecordingState(paused: true, discardBuffersRequestedAt: Date()))
    await source.discardBuffered()
    await source.stop()
    #expect(try store.search("continues").isEmpty)
}

@Test func lockingEndsHeldGrowthBeforeAnotherWindowCanBeCaptured() async throws {
    let (pipeline, store) = try makeHoldingPipeline([
        makeSnapshot("draft", at: 0),
        makeSnapshot("draft continues", at: 2),
        makeSnapshot("draft again", at: 6),
    ])
    let gate = AwayGate()
    let source = ScreenTextSource(
        pipeline: pipeline,
        interval: 2,
        isTrusted: { true },
        isAway: { gate.isAway }
    )
    await source.tick()
    await source.tick()
    gate.set(.screenLocked, active: true)
    await source.tick()
    #expect(try store.search("continues").count == 1)
    #expect(try store.search("again").isEmpty)
    gate.set(.screenLocked, active: false)
    await source.tick()
    #expect(try store.search("again").count == 1)
}
