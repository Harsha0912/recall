import Foundation
import RecallCore
import RecallScreen
import Testing

@testable import RecallKit
@testable import RecallStorage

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
    #expect(moment.text == added)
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

private let chatLines = (0..<400).map {
    "reply \($0) zeta\($0)" + String(repeating: " lorem", count: 11)
}

private func chatWindow(
    _ range: Range<Int>,
    _ extra: [String] = [],
    at seconds: Double
) -> ScreenSnapshot {
    makeSnapshot((chatLines[range] + extra).joined(separator: "\n"), title: "Chat", at: seconds)
}

private func storedCharacters(_ store: MomentStore) throws -> Int {
    try store.moments(from: .distantPast, to: .distantFuture).reduce(0) { $0 + $1.text.count }
}

@Test func aLongChatStoresItsNewLinesInsteadOfTheWholeWindowAgain() throws {
    let snapshots = (0..<40).map { chatWindow($0..<($0 + 300), at: Double($0) * 2) }
    let window = snapshots[0].text.count
    let (pipeline, store) = try makePipeline(snapshots)

    for _ in snapshots {
        try pipeline.captureOnce()
    }

    #expect(window > 20_000)
    #expect(try storedCharacters(store) < window + 39 * 2 * chatLines[0].count)
    #expect(try store.count() == 2)
    #expect(try store.search("zeta338").count == 1)
    #expect(try store.search("zeta0").count == 1)
}

@Test func aReplyStreamingIntoALongChatKeepsOnlyItsLongestLine() throws {
    let (pipeline, store) = try makePipeline([
        chatWindow(0..<300, at: 0),
        chatWindow(1..<301, at: 2),
        chatWindow(1..<301, ["The answer is"], at: 4),
        chatWindow(1..<301, ["The answer is forty"], at: 6),
        chatWindow(1..<301, ["The answer is forty two"], at: 8),
    ])

    var last = CaptureOutcome.unchanged
    for _ in 0..<5 {
        last = try pipeline.captureOnce()
    }

    #expect(try store.count() == 2)
    #expect(savedText(last) == "\(chatLines[300])\nThe answer is forty two")
}

@Test func newLinesOfALongChatAreRedactedWithTheWholeWindowInView() throws {
    let value = "Q7mZ2pX9vL3kR8tW1yB6nC4d"
    let (pipeline, store) = try makePipeline([
        chatWindow(0..<300, at: 0),
        chatWindow(1..<300, ["api_key:"], at: 2),
        chatWindow(2..<300, ["api_key:", value], at: 4),
    ])

    try pipeline.captureOnce()
    try pipeline.captureOnce()
    let third = try #require(savedText(try pipeline.captureOnce()))

    #expect(try store.count() == 2)
    #expect(third.hasSuffix("api_key:\n[REDACTED:api-key]"))
    let stored = try store.moments(from: .distantPast, to: .distantFuture)
    #expect(stored.allSatisfy { !$0.text.contains(value) })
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

@Test(arguments: [true, false])
func aFailedOrSupersededWriteStillMasksTheNextScreen(abort: Bool) throws {
    let value = "Q7mZ2pX9vL3kR8tW1yB6nC4d"
    let (pipeline, store) = try makeHoldingPipeline([
        makeSnapshot("Settings", at: 0),
        makeSnapshot("Settings\napi_key:\n\(value)\nRegion", at: 2),
        makeSnapshot("Settings\n\(value)\nRegion\nSave", at: 4),
        makeSnapshot("Settings\n\(value)\nRegion\nSave\nCancel", at: 32),
    ])

    try pipeline.captureOnce()
    #expect(try pipeline.captureOnce() == .held)
    if abort {
        try store.database.execute(
            """
            CREATE TEMP TRIGGER abort_update BEFORE UPDATE ON moments
            BEGIN SELECT RAISE(ABORT, 'fixture abort'); END
            """
        )
        do {
            try pipeline.captureOnce()
            Issue.record("The update did not abort")
        } catch StorageError.sqlite(_, let message) {
            #expect(message.contains("fixture abort"))
        }
        try store.database.execute("DROP TRIGGER abort_update")
    } else {
        var replacement = try #require(try store.search("Settings").first?.moment)
        replacement.text = "replacement"
        try store.update(replacement)
        #expect(try pipeline.captureOnce() == .unchanged)
        #expect(try store.search("replacement").count == 1)
    }

    try pipeline.captureOnce()
    let recovered = try #require(try store.search("Cancel").first?.moment)
    #expect(recovered.text.contains("[REDACTED:api-key]"))
    #expect(!recovered.text.contains(value))
}

@Test(arguments: [true, false])
func aFailedWindowSwitchKeepsEachWindowsOwnMask(returnToFirst: Bool) throws {
    let first = "Q7mZ2pX9vL3kR8tW1yB6nC4d"
    let second = "P2gW9jK8aB7zY6mC5uR4sN3x"
    let (pipeline, store) = try makeHoldingPipeline([
        makeSnapshot("api_key:\n\(first)", title: "First", at: 0),
        makeSnapshot("api_key:\n\(second)", title: "Second", at: 2),
        makeSnapshot(
            "\(returnToFirst ? first : second)\nRecovered",
            title: returnToFirst ? "First" : "Second",
            at: 4
        ),
    ])
    try pipeline.captureOnce()
    try store.database.execute(
        """
        CREATE TEMP TRIGGER abort_switch BEFORE INSERT ON moments
        BEGIN SELECT RAISE(ABORT, 'fixture abort'); END
        """
    )
    do {
        try pipeline.captureOnce()
        Issue.record("The new window insert did not abort")
    } catch StorageError.sqlite(_, let message) {
        #expect(message.contains("fixture abort"))
    }
    try store.database.execute("DROP TRIGGER abort_switch")

    try pipeline.captureOnce()
    let recovered = try #require(try store.search("Recovered").first?.moment)
    #expect(recovered.text.contains("[REDACTED:api-key]"))
    #expect(!recovered.text.contains(first))
    #expect(!recovered.text.contains(second))
}

@Test func resumingAfterStopKeepsMaskingWhenTheLabelScrolledAway() async throws {
    let value = "Q7mZ2pX9vL3kR8tW1yB6nC4d"
    let (pipeline, store) = try makeHoldingPipeline([
        makeSnapshot("Settings", at: 0),
        makeSnapshot("Settings\napi_key:\n\(value)\nRegion", at: 2),
        makeSnapshot("Settings\n\(value)\nRegion\nSave", at: 4),
    ])
    let source = ScreenTextSource(pipeline: pipeline, interval: 2, isTrusted: { true })
    await source.tick()
    await source.tick()
    await source.stop()
    await source.tick()
    let next = try #require(try store.search("Save").first?.moment)
    #expect(next.text.contains("[REDACTED:api-key]"))
    #expect(!next.text.contains(value))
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

@Test func scrollingPastTheCapFlushesRedactedGrowthBeforeSavingOnlyNewLines() throws {
    let value = "Q7mZ2pX9vL3kR8tW1yB6nC4d"
    let (pipeline, store) = try makeHoldingPipeline([
        chatWindow(0..<300, at: 0),
        chatWindow(0..<300, ["pending", "api_key:", value], at: 2),
        chatWindow(1..<301, at: 4),
    ])

    try pipeline.captureOnce()
    #expect(try pipeline.captureOnce() == .held)
    #expect(try store.search("pending").isEmpty)
    let split = try pipeline.captureOnce()
    guard case .saved(let rest) = split else {
        Issue.record("expected the scroll to start a new moment")
        return
    }
    #expect(rest.text == chatLines[300])
    #expect(try store.count() == 2)
    let first = try #require(try store.search("pending").first?.moment)
    #expect(first.updatedAt == Date(timeIntervalSince1970: 2))
    #expect(first.text.contains("[REDACTED:api-key]"))
    #expect(!first.text.contains(value))
}

private func longWindow(_ rows: Range<Int>, at seconds: TimeInterval, newest: Bool = true)
    -> ScreenSnapshot
{
    let text = rows.map { "row \($0) of what the program printed" }.joined(separator: "\n")
    var snapshot = makeSnapshot(text, at: 1_800_000_000 + seconds)
    snapshot.isNewestPart = newest
    return snapshot
}

@Test func aVeryLongWindowSavesOnlyItsNewLinesAfterAQuietMinute() throws {
    let (pipeline, store) = try makePipeline([
        longWindow(0..<1_000, at: 0),
        longWindow(5..<1_005, at: 90),
        longWindow(5..<1_004, at: 180),
        longWindow(8..<1_008, at: 270),
    ])
    for _ in 0..<4 { try pipeline.captureOnce() }
    let texts = try store.recentMoments(from: .distantPast, to: .distantFuture, limit: 10)
        .sorted { $0.timestamp < $1.timestamp }.map(\.text)
    #expect(texts.count == 3)
    #expect(texts[0].hasSuffix("row 999 of what the program printed"))
    #expect(texts[1].split(separator: "\n").count == 5)
    #expect(texts[2].contains("row 1007 of") && texts[2].split(separator: "\n").count == 3)
}

@Test func otherWindowsStillStartAFullMomentAfterAQuietMinute() throws {
    let (pipeline, store) = try makePipeline([
        longWindow(0..<1_000, at: 0, newest: false),
        longWindow(5..<1_005, at: 90, newest: false),
        longWindow(5_000..<6_000, at: 180),
        longWindow(8_000..<9_000, at: 270),
    ])
    for _ in 0..<4 { try pipeline.captureOnce() }
    let saved = try store.recentMoments(from: .distantPast, to: .distantFuture, limit: 10)
    #expect(saved.count == 4)
    #expect(saved.allSatisfy { $0.text.split(separator: "\n").count == 1_000 })
}

private func savedRows(_ store: MomentStore) throws -> [[Substring]] {
    try store.recentMoments(from: .distantPast, to: .distantFuture, limit: 10)
        .sorted { $0.timestamp < $1.timestamp }
        .map { $0.text.split(separator: "\n") }
}

@Test func aFailedSaveOfNewLinesIsTriedAgain() throws {
    let (pipeline, store) = try makePipeline([
        longWindow(0..<1_000, at: 0),
        longWindow(5..<1_005, at: 90),
        longWindow(5..<1_005, at: 92),
    ])
    try pipeline.captureOnce()
    try store.database.execute(
        """
        CREATE TEMP TRIGGER abort_lines BEFORE INSERT ON moments
        BEGIN SELECT RAISE(ABORT, 'fixture abort'); END
        """
    )
    #expect(throws: StorageError.self) { try pipeline.captureOnce() }
    try store.database.execute("DROP TRIGGER abort_lines")
    try pipeline.captureOnce()
    #expect(try savedRows(store).map(\.count) == [1_000, 5])
}

@Test func aLongWindowReadDuringAPauseIsForgottenAndLaterSavesItsNewLines() throws {
    let (_, store) = try makePipeline([])
    let provider = FakeSnapshotProvider([
        longWindow(0..<1_000, at: 0),
        longWindow(5..<1_005, at: 90),
        longWindow(8..<1_008, at: 180),
    ])
    let pipeline = CapturePipeline(provider: provider, store: store, exclusions: .defaults)
    try pipeline.captureOnce()
    let before = provider.forgetCount
    var asks = 0
    pipeline.maySave = {
        asks += 1
        return asks == 1
    }
    #expect(try pipeline.captureOnce() == .nothingOnScreen)
    #expect(provider.forgetCount == before + 1)
    pipeline.maySave = { true }
    try pipeline.captureOnce()
    #expect(try savedRows(store).map(\.count) == [1_000, 8])
}

@Test func aLongWindowStartsAgainInFullAfterADelete() throws {
    let (pipeline, store) = try makePipeline([
        longWindow(0..<1_000, at: 0),
        longWindow(5..<1_005, at: 90),
    ])
    var deletes = 0
    pipeline.discards = { deletes }
    try pipeline.captureOnce()
    deletes = 1
    try pipeline.captureOnce()
    #expect(try savedRows(store).map(\.count) == [1_000, 1_000])
}

@Test func aHeldLongWindowIsSavedBeforeItsNewLines() throws {
    let (pipeline, store) = try makeHoldingPipeline([
        longWindow(0..<1_000, at: 0),
        longWindow(0..<1_001, at: 2),
        longWindow(5..<1_005, at: 92),
    ])
    try pipeline.captureOnce()
    #expect(try pipeline.captureOnce() == .held)
    try pipeline.captureOnce()
    #expect(try savedRows(store).map(\.count) == [1_001, 4])
}

@Test func aNewLineOfALongWindowIsMaskedByItsOldLabel() throws {
    let value = "Q7mZ2pX9vL3kR8tW1yB6nC4d"
    var first = longWindow(0..<1_000, at: 0)
    first.text += "\napi_key:"
    var next = longWindow(5..<1_000, at: 90)
    next.text += "\napi_key:\n" + value
    let (pipeline, store) = try makePipeline([first, next])
    try pipeline.captureOnce()
    try pipeline.captureOnce()
    #expect(try savedRows(store).last == ["[REDACTED:api-key]"])
}
