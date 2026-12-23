import Foundation
import RecallCore
import RecallProcessTestSupport
import Testing

@testable import RecallScreen

private let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
    return calendar
}()

private let noon = utc.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 12)) ?? .now

private func at(_ seconds: TimeInterval) -> Date {
    noon.addingTimeInterval(seconds)
}

@Test func blockedFramesAddUpTheTimeSkippedToday() {
    var skip = PrivacySkip()
    for second in stride(from: 0.0, through: 120, by: 2) {
        skip.blocked(app: "Google Chrome", at: at(second), calendar: utc)
    }
    skip.allowed()
    skip.blocked(app: "Safari", at: at(300), calendar: utc)
    skip.blocked(app: "Safari", at: at(330), calendar: utc)

    #expect(skip.skippedToday(now: at(400), calendar: utc) == 130)
    #expect(skip.app == "Safari")
    let latest = at(330).formatted(date: .omitted, time: .shortened)
    #expect(
        skip.note(now: at(400), calendar: utc)?.contains("last frame skipped at \(latest)") == true
    )
}

@Test func anAllowedFrameEndsTheSkipButKeepsTheTotal() {
    var skip = PrivacySkip()
    skip.blocked(app: "Google Chrome", at: at(0), calendar: utc)
    skip.blocked(app: "Google Chrome", at: at(5), calendar: utc)
    skip.allowed()

    #expect(skip.note(now: at(10), calendar: utc) == nil)
    #expect(skip.skippedToday(now: at(10), calendar: utc) == 5)
}

@Test func theTotalStartsAgainOnANewDay() {
    var skip = PrivacySkip()
    skip.blocked(app: "Google Chrome", at: at(0), calendar: utc)
    skip.blocked(app: "Google Chrome", at: at(8), calendar: utc)

    #expect(skip.skippedToday(now: at(86_400), calendar: utc) == 0)
    skip.blocked(app: "Google Chrome", at: at(43_195), calendar: utc)
    skip.blocked(app: "Google Chrome", at: at(43_205), calendar: utc)
    #expect(skip.skippedToday(now: at(43_210), calendar: utc) == 5)
}

@Test func theNoteNamesOnlyTheApp() throws {
    var skip = PrivacySkip()
    skip.blocked(app: "Google Chrome", at: at(0), calendar: utc)
    skip.blocked(app: "Google Chrome", at: at(9), calendar: utc)

    let note = try #require(skip.note(now: at(9), calendar: utc))
    #expect(note.contains("private window in front (Google Chrome)"))
    #expect(note.hasSuffix("9 s skipped today"))
}

@Test func theVisualRecordStatusReportsTheLastSkippedFrameUntilAnAllowedFrame() async throws {
    let test = try VisualTestFolder()
    let source = FakeFrameSource()
    let frontWindow = FakeFrontWindow()
    let frames = FrameRecorder(
        context: test.context,
        source: source,
        frontWindow: frontWindow,
        now: { moment(100) }
    )
    try await frames.start()
    frontWindow.set(.privateWindow)
    await source.send(squareFrame(x: 0, at: 0))
    await source.send(squareFrame(x: 100, at: 2))
    try await waitUntil { await frames.frameCounts().droppedForPrivacy == 2 }

    let blocked = await frames.statusLine()
    frontWindow.set(.browserURLUnavailable)
    await source.send(squareFrame(x: 100, at: 3))
    try await waitUntil { await frames.frameCounts().droppedForPrivacy == 3 }
    let unread = await frames.statusLine()
    let details = await (frames as any StatusSource).statusDetails()
    frontWindow.set(nil)
    await source.send(squareFrame(x: 0, at: 4))
    try await waitUntil { await frames.frameCounts().seen == 4 }
    let after = await frames.statusLine()
    await frames.stop()

    #expect(blocked.contains("last frame skipped at"))
    #expect(blocked.contains("private window in front (Google Chrome)"))
    #expect(unread.contains("browser address unavailable"))
    #expect(!unread.contains("private window"))
    #expect(details.first?.contains("1 browser address unavailable") == true)
    #expect(!after.contains("last frame skipped"))
}

@Test func onlyTheCurrentReasonIsShownAndBlockedAddressesAreNeverPrinted() throws {
    var skip = PrivacySkip()
    skip.blocked(app: "Browser", at: at(0), drop: .browserAddressUnavailable, calendar: utc)
    let blocked = FrameDrop.front(.blockedHost("hidden.example"))
    skip.blocked(app: "Browser", at: at(8), drop: blocked, calendar: utc)
    let note = try #require(skip.note(now: at(8), calendar: utc))
    #expect(note.contains("blocked site in front"))
    #expect(!note.contains("hidden.example"))
    #expect(!note.contains("address unavailable"))
    #expect(skip.skippedToday(now: at(8), calendar: utc) == 8)
}

@Test func anIdleScreenReportsOnePastDropWithoutClaimingAnOngoingSkip() throws {
    var skip = PrivacySkip()
    skip.blocked(app: "Browser", at: noon, drop: .browserAddressUnavailable, calendar: utc)
    let idle = try #require(skip.note(now: at(3600), calendar: utc))
    let time = noon.formatted(date: .omitted, time: .shortened)
    #expect(
        idle
            == "last frame skipped at \(time), browser address unavailable (Browser)"
    )
    let tomorrow = try #require(skip.note(now: at(86400), calendar: utc))
    let timestamp = noon.formatted(date: .numeric, time: .shortened)
    #expect(tomorrow.contains("last frame skipped at \(timestamp)"))
}
