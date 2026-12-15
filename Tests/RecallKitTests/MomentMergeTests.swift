import Foundation
import RecallKit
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
