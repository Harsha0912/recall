import Foundation
import RecallCore
import Testing

@testable import RecallKit
@testable import RecallStorage

private let quarter = 0.25 * clockDay

@Test(arguments: [3.0, 14.5, 31.0, 91.0, 365.0])
func nothingIsDeletedWhenTheClockJumpsAhead(days: Double) throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)

    try app.timer(clock: history.truth.addingTimeInterval(5 + days * clockDay))

    #expect(try history.left() == before)
}

@Test func nothingIsLostWhenTheClockIsPutRightWithinTheDay() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)

    for step in 0..<3 {
        let passed = Double(step) * quarter + 5
        try app.timer(clock: history.truth.addingTimeInterval(365 * clockDay + passed))
    }
    try app.timer(clock: history.truth.addingTimeInterval(3 * quarter))

    #expect(try history.left() == before)
}

@Test func restartsWhileTheClockIsWrongLoseNothing() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)

    for step in 0..<3 {
        var restarted = try history.restartedApp()
        let passed = Double(step) * quarter + 5
        try restarted.timer(clock: history.truth.addingTimeInterval(365 * clockDay + passed))
    }
    var last = try history.restartedApp()
    try last.timer(clock: history.truth.addingTimeInterval(3 * quarter))

    #expect(try history.left() == before)
}

@Test func recordingUnderTheWrongDateDoesNotEndTheWait() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)
    let wrong = history.truth.addingTimeInterval(365 * clockDay)
    for step in 0..<4 {
        try history.text(wrong.addingTimeInterval(Double(step) * quarter))
        var restarted = try history.restartedApp()
        try restarted.timer(clock: wrong.addingTimeInterval(Double(step) * quarter + 5))
    }

    let left = try history.left()
    #expect(left.video == before.video && left.sound == before.sound)
    #expect(left.text == before.text + 4 && left.pins == before.pins)
}

@Test func aClockThatStaysWrongDeletesNothingWithoutAnAnswer() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)

    for step in 0..<40 {
        let passed = Double(step) * quarter + 5
        try app.timer(clock: history.truth.addingTimeInterval(365 * clockDay + passed))
    }

    #expect(try history.left() == before)
}

@Test func theStorageLimitKeepsTheLastDayWhenTheClockIsAhead() throws {
    let history = try ClockHistory(ages: [0.04, 0.3, 0.6, 0.95])
    defer { history.remove() }
    let policy = RetentionPolicy(
        videoDays: 14,
        audioDays: 30,
        textDays: 90,
        budgetBytes: 1_000_000
    )
    var app = history.app(policy)
    try app.timer(clock: history.truth)
    #expect(try history.left().newVideo == 4)

    try app.timer(clock: history.truth.addingTimeInterval(3 * clockDay))

    #expect(try history.left().newVideo == 4)
}

@Test func controlOldRecordingsStillGoWhenTheClockIsRight() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    var app = history.app()
    for step in 0...80 {
        let now = history.truth.addingTimeInterval(Double(step) * quarter)
        try history.text(now)
        try app.timer(clock: now)
    }

    let left = try history.left()
    #expect(left.video == 0)
    #expect(left.sound == 6)
}

@Test func controlAMacThatWasReallyOffCleansUpOnceTheDateIsConfirmed() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    var app = history.app()
    try app.timer(clock: history.truth)
    var back = try history.restartedApp()
    let returned = history.truth.addingTimeInterval(120 * clockDay)
    try back.timer(clock: returned)
    try back.sayTheDateIsRight()
    for step in 1...8 {
        try back.timer(clock: returned.addingTimeInterval(Double(step) * quarter))
    }

    #expect(try history.left() == ClockLeft())
}

extension ClockApp {
    func sayTheDateIsRight() throws {}
}
