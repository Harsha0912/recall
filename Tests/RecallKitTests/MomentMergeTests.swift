import Foundation
import RecallKit
import Testing

/// A chat reply streaming into one window, two seconds apart.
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

/// "Hi" scrolls away and the line left on screen only starts with "Hi".
@Test func lineThatScrolledAwayIsNotTakenForAGrownLine() throws {
    let (pipeline, store) = try makePipeline([
        makeSnapshot("Hi\nHistory of Rome", at: 0),
        makeSnapshot("History of Rome", at: 2),
    ])

    try pipeline.captureOnce()
    let second = try pipeline.captureOnce()

    guard case .saved = second else {
        Issue.record("expected a new moment, got \(second)")
        return
    }
    #expect(try store.count() == 2)
    #expect(try store.search("Hi").count == 1)
}

/// "Hi" scrolls away and a new line that starts with "Hi" appears below.
@Test func lineThatScrolledAwayIsNotTakenForANewLineBelow() throws {
    let (pipeline, store) = try makePipeline([
        makeSnapshot("Hi\nHistory of Rome", at: 0),
        makeSnapshot("History of Rome\nHistory of Greece", at: 2),
    ])

    try pipeline.captureOnce()
    let second = try pipeline.captureOnce()

    guard case .saved = second else {
        Issue.record("expected a new moment, got \(second)")
        return
    }
    #expect(try store.count() == 2)
    #expect(try store.search("Hi").count == 1)
}
