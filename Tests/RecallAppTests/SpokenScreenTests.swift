import AppKit
import Foundation
import RecallCore
import RecallKit
import RecallScreen
import RecallStorage
import Testing

@testable import RecallApp

private let red: UInt32 = 0xFFFF_0000
private let blue: UInt32 = 0xFF00_00FF

private func span(_ fixture: TimelineFixture, _ lower: TimeInterval, _ upper: TimeInterval)
    -> RecentReplayWindow
{
    RecentReplayWindow(
        start: fixture.start.addingTimeInterval(lower),
        end: fixture.start.addingTimeInterval(upper)
    )
}

private func seconds(_ frame: TimelineFrame?, _ fixture: TimelineFixture) -> TimeInterval? {
    frame.map { $0.record.capturedAt.timeIntervalSince(fixture.start) }
}

@MainActor @Test(.timeLimit(.minutes(1)))
func spokenDetailShowsTheSavedScreenAtTheSpokenSecondAndFollowsSeeking() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let context = fixture.context
    _ = try fixture.moment(0, app: "Notes")
    try await fixture.movie(10, first: red, second: blue)
    let tape = try fixture.recording(8, seconds: 6)
    let spoken = try fixture.speech(9, length: 4, segment: tape)
    let model = MomentDetailModel()

    await model.load(
        item: spoken,
        context: context,
        now: fixture.start.addingTimeInterval(3_600)
    )
    await model.settled()

    #expect(model.audioRange != nil)
    #expect(model.screen?.frames.map { seconds($0, fixture) } == [10, 10.75])
    #expect(model.screenFrame == nil)
    #expect(model.image == nil)
    #expect(model.screenAccessibilityLabel == nil)

    model.seek(to: 1.2)
    await model.settled()
    #expect(seconds(model.screenFrame, fixture) == 10)
    #expect(try TimelineFixture.color(of: model.image).redComponent > 0.8)
    let saved = fixture.start.addingTimeInterval(10).formatted(date: .abbreviated, time: .standard)
    #expect(model.screenAccessibilityLabel == "Screen frame saved at \(saved)")

    model.seek(to: 2)
    await model.settled()
    #expect(seconds(model.screenFrame, fixture) == 10.75)
    #expect(try TimelineFixture.color(of: model.image).blueComponent > 0.8)
    #expect(abs((model.screenAge ?? -1) - 0.25) < 0.001)

    model.seek(to: 2.6)
    await model.settled()
    #expect(model.screenFrame == nil)
    #expect(model.image == nil)

    model.seek(to: 3.9)
    await model.settled()
    #expect(model.screenFrame == nil)
    #expect(model.image == nil)

    model.stop()
    #expect(model.screen == nil)
    #expect(model.screenFrame == nil)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func spokenDetailStartsTheNextResultAtItsOwnBeginning() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let context = fixture.context
    _ = try fixture.moment(0, app: "Notes")
    try await fixture.movie(10, first: red, second: blue)
    let tape = try fixture.recording(8, seconds: 6)
    let first = try fixture.speech(9, length: 4, segment: tape)
    let silent = try fixture.speech(10, length: 4)
    let now = fixture.start.addingTimeInterval(3_600)
    let model = MomentDetailModel()
    defer { model.stop() }

    await model.load(item: first, context: context, now: now)
    model.seek(to: 3)
    #expect(model.position == 3)
    await model.load(item: silent, context: context, now: now)
    await model.settled()

    #expect(model.audioRange == nil && model.audioMessage != nil)
    #expect(model.position == 0)
    #expect(seconds(model.screenFrame, fixture) == 10)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func spokenDetailPicksUpAFrameSavedAfterItOpened() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let context = fixture.context
    _ = try fixture.moment(0, app: "Notes")
    let tape = try fixture.recording(8, seconds: 6)
    let spoken = try fixture.speech(9, length: 4, segment: tape)
    let model = MomentDetailModel()
    let segment = FrameRecorder.segmentDuration(environment: ProcessInfo.processInfo.environment)
    var checks = 0

    await model.load(
        item: spoken,
        context: context,
        now: fixture.start.addingTimeInterval(13 + segment + 27),
        wait: { _ in
            checks += 1
            #expect(model.waitingForFrames)
            #expect(model.screen?.frames.isEmpty == true)
            try await fixture.movie(10, first: red, second: blue)
        }
    )

    #expect(checks == 1)
    #expect(!model.waitingForFrames)
    #expect(model.previewMessage == nil)
    #expect(model.screen?.frames.map { seconds($0, fixture) } == [10, 10.75])
    model.seek(to: 1.5)
    await model.settled()
    #expect(seconds(model.screenFrame, fixture) == 10)
    #expect(model.image != nil)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func spokenDetailRechecksTheFrameWhenItIsShown() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let context = fixture.context
    _ = try fixture.moment(0, app: "Notes")
    try await fixture.movie(10, first: red, second: blue)
    let tape = try fixture.recording(8, seconds: 6)
    let spoken = try fixture.speech(9, length: 4, segment: tape)
    let model = MomentDetailModel()
    await model.load(
        item: spoken,
        context: context,
        now: fixture.start.addingTimeInterval(3_600)
    )

    try context.database.moments.delete(
        from: fixture.start,
        to: fixture.start.addingTimeInterval(1)
    )
    model.seek(to: 1.2)
    await model.settled()

    #expect(model.screenFrame != nil)
    #expect(model.image == nil)
    #expect(model.previewMessage == "This frame is no longer available.")
}

@Test func oneSpokenSecondShowsTheSameSavedFrameInDetailFocusedAndReplay() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let context = fixture.context
    _ = try fixture.moment(20, updated: 30, app: "Later")
    try fixture.frameRows([23, 26, 35, 50])
    let spoken = try fixture.speech(34, length: 4)
    let window = span(fixture, 0, 60)
    let replay = try await TimelineEvidence.load(
        items: try await RecentReplayWindow.items(in: window, context: context),
        context: context,
        window: window
    )
    let focused = try await TimelineEvidence.load(items: [spoken], context: context)
    let detail = try await TimelineEvidence.screen(during: span(fixture, 34, 38), context: context)

    #expect(focused.selection.length == 4)
    #expect(focused.lines.map(\.source) == [try timelineSource(spoken)])
    #expect(focused.frames.map { $0.map { seconds($0, fixture) } } == [[35]])
    for second in [34.5, 35, 36.5, 37.5] {
        let time = fixture.start.addingTimeInterval(second)
        let inReplay = try #require(replay.selection.place(at: second))
        let inFocused = try #require(focused.selection.place(at: second - 34))
        #expect(inReplay.time == time)
        #expect(inFocused.time == time)
        #expect(replay.frame(at: inReplay) == detail.frame(at: time))
        #expect(focused.frame(at: inFocused) == detail.frame(at: time))
    }
    #expect(seconds(detail.frame(at: fixture.start.addingTimeInterval(34.5)), fixture) == nil)
    #expect(seconds(detail.frame(at: fixture.start.addingTimeInterval(35)), fixture) == 35)
    #expect(seconds(detail.frame(at: fixture.start.addingTimeInterval(36.5)), fixture) == 35)
    #expect(seconds(detail.frame(at: fixture.start.addingTimeInterval(37.5)), fixture) == nil)
}

@Test func spokenScreenShowsOnlyFramesSavedNearTheSpokenSecond() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let context = fixture.context
    _ = try fixture.moment(0, updated: 12, app: "Long")
    let brief = try fixture.moment(14, app: "Brief")
    try fixture.frameRows([2, 9, 14.5, 21])
    let screen = try await TimelineEvidence.screen(during: span(fixture, 8, 20), context: context)
    func shown(_ second: TimeInterval) -> TimeInterval? {
        seconds(screen.frame(at: fixture.start.addingTimeInterval(second)), fixture)
    }

    #expect(screen.frames.map { seconds($0, fixture) } == [9, 14.5])
    #expect(shown(8.5) == nil)
    #expect(shown(10) == 9)
    #expect(shown(11.5) == nil)
    #expect(shown(12.5) == nil)
    #expect(shown(15) == 14.5)
    #expect(shown(16.5) == nil)
    #expect(shown(19.9) == nil)

    guard case .screen(let briefMoment) = brief.source else {
        Issue.record("Expected a screen moment")
        return
    }
    var hidden = context
    hidden.database = context.database.hiding(ShareFilter(bundleIDs: ["test.Brief"]))
    let withoutBrief = try await TimelineEvidence.screen(
        during: span(fixture, 8, 20),
        context: hidden
    )
    #expect(withoutBrief.frames.allSatisfy { $0.momentID != briefMoment.id })
    #expect(withoutBrief.frame(at: fixture.start.addingTimeInterval(15)) == nil)

    try context.database.moments.delete(
        from: fixture.start.addingTimeInterval(13),
        to: fixture.start.addingTimeInterval(14.5)
    )
    let deleted = try await TimelineEvidence.screen(during: span(fixture, 8, 20), context: context)
    #expect(deleted.frames.map { seconds($0, fixture) } == [9])
    #expect(deleted.frame(at: fixture.start.addingTimeInterval(15)) == nil)
}

@Test func spokenScreenLeavesUnownedFramesAndOtherSpeechOut() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let context = fixture.context
    try fixture.frameRows([-5, -4.5])
    _ = try fixture.moment(0, app: "Notes")
    try fixture.frameRows([0.5, 6])
    let early = try fixture.speech(-6, length: 3)
    let spoken = try fixture.speech(0, length: 4)
    _ = try fixture.speech(2, length: 3, text: "Unselected")

    let none = try await TimelineEvidence.load(items: [early], context: context)
    #expect(none.frames == [[]])
    let focused = try await TimelineEvidence.load(items: [spoken], context: context)
    #expect(focused.lines.map(\.text) == ["Synthetic speech"])
    #expect(focused.selection.length == 4)
    #expect(focused.frames.map { $0.map { seconds($0, fixture) } } == [[0.5]])
    #expect(focused.showsScreen(in: 0) == false)
}

@Test func spokenScreenRejectsUnclearDisplaysAndLinksAcrossAGap() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let context = fixture.context
    let database = context.database
    func saved(_ lower: TimeInterval, _ upper: TimeInterval) async throws -> [TimeInterval?] {
        try await TimelineEvidence.screen(during: span(fixture, lower, upper), context: context)
            .frames.map { seconds($0, fixture) }
    }

    _ = try fixture.moment(0, app: "Notes")
    try fixture.frameRows([1, 3])
    try fixture.frameRows([2], display: 2)
    #expect(try await saved(0, 4) == [])

    _ = try fixture.moment(10, updated: 12, app: "Mail")
    try fixture.frameRows([17, 18])
    #expect(try await saved(16, 20) == [17, 18])
    try database.moments.recordAway(
        from: fixture.start.addingTimeInterval(14),
        to: fixture.start.addingTimeInterval(16)
    )
    #expect(try await saved(16, 20) == [])

    _ = try fixture.moment(30, app: "First")
    try fixture.frameRows([33, 34])
    #expect(try await saved(32, 36) == [33, 34])
    _ = try fixture.moment(32, app: "Late")
    #expect(try await saved(32, 36) == [])

    _ = try fixture.moment(39, app: "Edge")
    try fixture.frameRows([40])
    let edge = try await TimelineEvidence.screen(during: span(fixture, 39, 45), context: context)
    #expect(seconds(edge.frame(at: fixture.start.addingTimeInterval(40.5)), fixture) == 40)
    #expect(edge.frame(at: fixture.start.addingTimeInterval(41.2)) == nil)
}

@Test func spokenScreenKeepsNoFrameThatNoSpokenSecondCouldShow() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let context = fixture.context
    _ = try fixture.moment(-10, updated: 10, app: "Reading")
    _ = try fixture.moment(5, app: "Popup")
    try fixture.frameRows([3.5])
    let spoken = try fixture.speech(0, length: 4)

    let screen = try await TimelineEvidence.screen(during: span(fixture, 0, 4), context: context)
    #expect(screen.frames.isEmpty)
    let focused = try await TimelineEvidence.load(items: [spoken], context: context)
    #expect(focused.frames == [[]])
}

private func heard(_ fixture: TimelineFixture, _ offset: TimeInterval, length: TimeInterval)
    throws -> SearchItem
{
    let whole = Int(length.rounded(.up)) + 1
    let tape = try fixture.recording(offset, seconds: whole)
    return try fixture.speech(offset, length: length, segment: tape)
}

private func everywhere(
    _ fixture: TimelineFixture,
    _ spoken: SearchItem,
    at instants: [TimeInterval],
    context: CaptureContext? = nil
) async throws -> [TimeInterval?] {
    let context = context ?? fixture.context
    guard case .audio(let record) = spoken.source else {
        Issue.record("Expected speech")
        return []
    }
    let window = span(fixture, 0, 60)
    let replay = try await TimelineEvidence.load(
        items: try await RecentReplayWindow.items(in: window, context: context),
        context: context,
        window: window
    )
    #expect(replay.selection.stretches.map(\.start) == [window.start])
    let focused = try await TimelineEvidence.load(items: [spoken], context: context)
    let detail = try await TimelineEvidence.screen(
        during: RecentReplayWindow(start: record.startedAt, end: record.endedAt),
        context: context
    )
    let began = record.startedAt.timeIntervalSince(fixture.start)
    var shown: [TimeInterval?] = []
    for instant in instants {
        let time = fixture.start.addingTimeInterval(instant)
        let inReplay = try #require(replay.selection.place(at: instant))
        let inFocused = try #require(focused.selection.place(at: instant - began))
        #expect(inReplay.time == time)
        #expect(inFocused.time == time)
        let fromDetail = detail.frame(at: time)
        #expect(focused.frame(at: inFocused) == fromDetail)
        #expect(replay.frame(at: inReplay) == fromDetail)
        shown.append(seconds(fromDetail, fixture))
    }
    return shown
}

@Test func aFrameSavedJustBeforeTheSpeechShowsAtItsFirstSyllableInDetailFocusedAndReplay()
    async throws
{
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let context = fixture.context
    _ = try fixture.moment(20, updated: 30, app: "Later")
    try fixture.frameRows([23, 26, 35, 40])
    let spoken = try heard(fixture, 35.25, length: 2.5)

    #expect(
        try await everywhere(fixture, spoken, at: [35.25, 35.5, 36.75, 37.25, 37.5])
            == [35, 35, 35, nil, nil]
    )
    let detail = try await TimelineEvidence.screen(
        during: span(fixture, 35.25, 37.75),
        context: context
    )
    #expect(detail.frames.map { seconds($0, fixture) } == [35])
    #expect(detail.frame(at: fixture.start.addingTimeInterval(35)) == nil)
    #expect(detail.frame(at: fixture.start.addingTimeInterval(35.2)) == nil)
    #expect(detail.frame(at: fixture.start.addingTimeInterval(37.8)) == nil)
    let focused = try await TimelineEvidence.load(items: [spoken], context: context)
    #expect(focused.selection.length == 2.5)
    #expect(focused.selection.stretches.map(\.start) == [fixture.start.addingTimeInterval(35.25)])
    #expect(focused.lines.map(\.source) == [try timelineSource(spoken)])
    #expect(focused.showsScreen(in: 0) == false)
}

@Test func aSpokenSecondNeverBorrowsALaterFrameOrOneAtTheDwellLimit() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    _ = try fixture.moment(20, updated: 30, app: "Later")
    try fixture.frameRows([33.25, 35.5, 38.5, 45])
    let spoken = try heard(fixture, 35.25, length: 5)

    #expect(
        try await everywhere(
            fixture,
            spoken,
            at: [35.25, 35.4, 35.5, 37.25, 37.5, 38, 38.5, 40]
        ) == [nil, nil, 35.5, 35.5, nil, nil, 38.5, 38.5]
    )
}

@Test func aFrameBeforeTheSpeechWithAnUnclearDisplayShowsNowhere() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    _ = try fixture.moment(20, updated: 30, app: "Later")
    try fixture.frameRows([35, 40])
    try fixture.frameRows([34.5], display: 2)
    let spoken = try heard(fixture, 35.25, length: 2.5)

    #expect(try await everywhere(fixture, spoken, at: [35.25, 36]) == [nil, nil])
}

@Test func aFrameBeforeTheSpeechOwnedByHiddenTextShowsNowhere() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let context = fixture.context
    _ = try fixture.moment(30, updated: 34.9, app: "Secret")
    try fixture.frameRows([35, 40])
    let spoken = try heard(fixture, 35.25, length: 2.5)
    #expect(try await everywhere(fixture, spoken, at: [35.25]) == [35])
    let wide: [TimeInterval] = [35.25, 35.5, 36, 37, 37.75]

    var hiding = context
    hiding.database = context.database.hiding(ShareFilter(bundleIDs: ["test.Secret"]))
    #expect(
        try await everywhere(fixture, spoken, at: wide, context: hiding) == wide.map { _ in nil }
    )
    let detail = try await TimelineEvidence.screen(
        during: span(fixture, 35.25, 37.75),
        context: hiding
    )
    #expect(detail.frames.isEmpty)
    #expect(detail.stretch.periods.isEmpty)
}

@Test func aDeletedFrameOrOwnerBeforeTheSpeechShowsNowhere() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let context = fixture.context
    _ = try fixture.moment(20, updated: 30, app: "Later")
    try fixture.frameRows([35, 40])
    let spoken = try heard(fixture, 35.25, length: 2.5)
    #expect(try await everywhere(fixture, spoken, at: [35.25]) == [35])
    let wide: [TimeInterval] = [35.25, 35.5, 36, 37, 37.75]
    _ = try context.database.deleteRecords(
        from: fixture.start.addingTimeInterval(34.9),
        to: fixture.start.addingTimeInterval(35.1)
    )
    #expect(try await everywhere(fixture, spoken, at: wide) == wide.map { _ in nil })

    let orphan = try TimelineFixture()
    defer { orphan.clean() }
    _ = try orphan.moment(20, updated: 30, app: "Later")
    try orphan.frameRows([35, 40])
    let unowned = try heard(orphan, 35.25, length: 2.5)
    #expect(try await everywhere(orphan, unowned, at: [35.25]) == [35])
    try orphan.context.database.moments.delete(
        from: orphan.start.addingTimeInterval(19),
        to: orphan.start.addingTimeInterval(21)
    )
    #expect(try await everywhere(orphan, unowned, at: wide) == wide.map { _ in nil })
}

@Test func aFrameSavedUnderThePriorSelectedMomentDoesNotCarryIntoTheSpeech() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let context = fixture.context
    let prior = try fixture.moment(33, updated: 35.1, app: "Prior")
    try fixture.frameRows([35])
    let spoken = try heard(fixture, 35.25, length: 2.5)

    #expect(try await everywhere(fixture, spoken, at: [35.25, 36]) == [nil, nil])
    let detail = try await TimelineEvidence.screen(
        during: span(fixture, 35.25, 37.75),
        context: context
    )
    #expect(detail.frames.isEmpty)

    let both = try await TimelineEvidence.load(items: [prior, spoken], context: context)
    #expect(both.selection.stretches.count == 2)
    #expect(both.spoken[0] == nil)
    #expect(both.spoken[1] != nil)
    #expect(abs(both.selection.length - 4.6) < 0.001)
    let first = try #require(both.selection.place(at: both.selection.starts[1]))
    #expect(first.stretch == 1)
    #expect(first.time == fixture.start.addingTimeInterval(35.25))
    #expect(both.frame(at: first) == nil)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func spokenDetailLabelsAFrameSavedJustBeforeTheSpeechAndDropsItWhenItsSegmentEnds()
    async throws
{
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let context = fixture.context
    _ = try fixture.moment(20, updated: 30, app: "Later")
    try await fixture.movie(34, first: red, second: blue)
    let tape = try fixture.recording(33, seconds: 6)
    let spoken = try fixture.speech(35, length: 3, segment: tape)
    let model = MomentDetailModel()

    await model.load(
        item: spoken,
        context: context,
        now: fixture.start.addingTimeInterval(3_600)
    )
    await model.settled()

    #expect(model.screen?.frames.map { seconds($0, fixture) } == [34.75])
    #expect(seconds(model.screenFrame, fixture) == 34.75)
    #expect(try TimelineFixture.color(of: model.image).blueComponent > 0.8)
    #expect(abs((model.screenAge ?? -1) - 0.25) < 0.001)
    let saved = fixture.start.addingTimeInterval(34.75)
        .formatted(date: .abbreviated, time: .standard)
    #expect(model.screenAccessibilityLabel == "Screen frame saved at \(saved)")

    model.seek(to: 0.4)
    await model.settled()
    #expect(seconds(model.screenFrame, fixture) == 34.75)
    #expect(abs((model.screenAge ?? -1) - 0.65) < 0.001)

    model.seek(to: 0.5)
    await model.settled()
    #expect(model.screenFrame == nil)
    #expect(model.image == nil)

    model.seek(to: 2.5)
    await model.settled()
    #expect(model.screenFrame == nil)
    #expect(model.image == nil)
    model.stop()
}

@Test func aLeadInFrameOnAnotherDisplayLeavesFramesSavedDuringTheSpeechAlone() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    _ = try fixture.moment(30, updated: 40, app: "Reading")
    try fixture.frameRows([33.5], display: 2)
    try fixture.frameRows([34.5, 36])
    let spoken = try heard(fixture, 35.25, length: 2.5)

    #expect(try await everywhere(fixture, spoken, at: [35.5, 36.5]) == [34.5, 36])
}

@Test func textThatStartsDuringTheSpeechStopsAFrameSavedBeforeIt() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    _ = try fixture.moment(20, updated: 30, app: "Later")
    _ = try fixture.moment(37.2, app: "Popup")
    try fixture.frameRows([35, 40])
    let spoken = try heard(fixture, 35.25, length: 2.5)

    #expect(try await everywhere(fixture, spoken, at: [36.9, 37.3]) == [35, nil])
}

@Test func aFrameSavedWhileEarlierBriefTextShowedDoesNotCarryIntoTheSpeech() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    _ = try fixture.moment(32, app: "Brief")
    try fixture.frameRows([33.5, 40])
    let spoken = try heard(fixture, 35, length: 2.5)

    #expect(try await everywhere(fixture, spoken, at: [35, 35.25]) == [nil, nil])
    let detail = try await TimelineEvidence.screen(
        during: span(fixture, 35, 37.5),
        context: fixture.context
    )
    #expect(detail.frames.isEmpty)
}

@Test func anOwnerSeenOnTwoDisplaysJustBeforeTheLeadInShowsNowhere() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    _ = try fixture.moment(20, updated: 33.75, app: "Long")
    try fixture.frameRows([32.25], display: 2)
    try fixture.frameRows([34.25, 40])
    let spoken = try heard(fixture, 35.25, length: 2.5)

    #expect(try await everywhere(fixture, spoken, at: [35.25, 35.5]) == [nil, nil])
}
