import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallApp

private func replayWindow(_ fixture: TimelineFixture, _ lower: TimeInterval, _ upper: TimeInterval)
    -> RecentReplayWindow
{
    RecentReplayWindow(
        start: fixture.start.addingTimeInterval(lower),
        end: fixture.start.addingTimeInterval(upper)
    )
}

@Test func replayFetchesEverythingOverlappingTheWindowInStableOrder() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let tape = try fixture.recording(-10, seconds: 32)
    let room = try fixture.recording(-10, seconds: 32, stream: .system)
    _ = try fixture.moment(-60, updated: -40, app: "Before")
    let spanning = try fixture.moment(-20, updated: 5, app: "Spanning")
    let system = try fixture.speech(30, stream: .system, segment: room, text: "Room")
    let mic = try fixture.speech(30, segment: tape, text: "Mic")
    let screen = try fixture.moment(30, updated: 32, app: "Tied")
    let earlySpeech = try fixture.speech(-5, length: 7, segment: tape, text: "Early")
    _ = try fixture.speech(40, segment: nil, text: "Unlinked")
    _ = try fixture.speech(42, segment: tape, text: "")
    _ = try fixture.speech(-8, length: 8, segment: tape, text: "Ends at start")
    _ = try fixture.moment(60, app: "At end")
    _ = try fixture.moment(70, app: "After")

    let items = try await RecentReplayWindow.items(
        in: replayWindow(fixture, 0, 60),
        context: fixture.context
    )

    #expect(
        items.map(\.source) == [spanning, earlySpeech, screen, mic, system].map(\.source)
    )
    let again = try await RecentReplayWindow.items(
        in: replayWindow(fixture, 0, 60),
        context: fixture.context
    )
    #expect(again == items)
    #expect(
        try await RecentReplayWindow.items(
            in: replayWindow(fixture, 10, 10),
            context: fixture.context
        ).isEmpty
    )
}

@Test func replayFetchPagesPastOnePageWithoutTruncating() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let count = RecentReplayWindow.pageSize * 2 + 7
    for index in 0..<count {
        _ = try fixture.moment(TimeInterval(index) * 0.5, app: "App\(index % 3)")
    }

    let items = try await RecentReplayWindow.items(
        in: replayWindow(fixture, 0, TimeInterval(count)),
        context: fixture.context
    )

    #expect(items.count == count)
    #expect(Set(items.map { try? timelineSource($0) }).count == count)
    #expect(items.map(\.time) == items.map(\.time).sorted())
}

@Test func replaySelectionKeepsOneContinuousClockClippedToTheWindow() throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let spanning = try fixture.moment(-20, updated: 5)
    let late = try fixture.moment(40, updated: 90)
    let words = try fixture.speech(10, length: 2)
    let window = replayWindow(fixture, 0, 60)
    let periods = [spanning, late, words].compactMap { TimelinePeriod($0) }

    let selection = TimelineSelection(window: window, periods: periods)

    #expect(selection.window == window)
    #expect(selection.stretches.count == 1)
    #expect(selection.length == 60)
    #expect(selection.skipped(before: 0) == nil)
    #expect(selection.place(at: 25)?.time == fixture.start.addingTimeInterval(25))
    #expect(selection.offset(of: try timelineSource(late)) == 40)
    let spans = selection.periods.map {
        [$0.start, $0.end].map { $0.timeIntervalSince(fixture.start) }
    }
    #expect(spans == [[0, 5], [10, 12], [40, 60]])
    #expect(selection.periods.first?.item == spanning)
    #expect(TimelineSelection(periods: periods).window == nil)
    #expect(TimelineSelection(window: window, periods: []).stretches.isEmpty)
}

@Test func replayFramesStayInsideTheWindowAndShowNothingThroughGaps() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let context = fixture.context
    _ = try fixture.moment(-40, updated: -30, app: "Unrelated")
    let spanning = try fixture.moment(-20, updated: 5, app: "Spanning")
    let later = try fixture.moment(20, updated: 30, app: "Later")
    try fixture.frameRows([-35, -15, -3, 23, 26, 35, 70])
    let window = replayWindow(fixture, 0, 60)
    let items = try await RecentReplayWindow.items(in: window, context: context)
    #expect(items.map(\.source) == [spanning, later].map(\.source))

    let evidence = try await TimelineEvidence.load(items: items, context: context, window: window)

    #expect(
        evidence.frames.map { $0.map { $0.record.capturedAt.timeIntervalSince(fixture.start) } }
            == [[-3, 23, 26, 35]]
    )
    func shown(_ offset: TimeInterval) -> TimeInterval? {
        evidence.selection.place(at: offset).flatMap { evidence.frame(at: $0) }.map {
            $0.record.capturedAt.timeIntervalSince(fixture.start)
        }
    }
    #expect(shown(0) == -3)
    #expect(shown(4) == -3)
    #expect(shown(10) == nil)
    #expect(shown(21) == 23)
    #expect(shown(27) == 26)
    #expect(shown(31) == nil)
    #expect(shown(37) == nil)
    #expect(shown(59) == nil)

    let focused = try await TimelineEvidence.load(items: [later], context: context)
    #expect(focused.selection.window == nil)
    #expect(
        focused.frames.map { $0.map { $0.record.capturedAt.timeIntervalSince(fixture.start) } }
            == [[23, 26]]
    )
}

@Test func replayShowsAFrameSavedAfterTheScreenTextEnded() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let context = fixture.context
    _ = try fixture.moment(-20, updated: 5, app: "Spanning")
    _ = try fixture.moment(20, updated: 30, app: "Later")
    try fixture.frameRows([-3, 23, 26, 35, 70])
    let window = replayWindow(fixture, 0, 60)
    let items = try await RecentReplayWindow.items(in: window, context: context)

    let evidence = try await TimelineEvidence.load(items: items, context: context, window: window)

    func shown(_ offset: TimeInterval) -> TimeInterval? {
        evidence.selection.place(at: offset).flatMap { evidence.frame(at: $0) }.map {
            $0.record.capturedAt.timeIntervalSince(fixture.start)
        }
    }
    #expect(shown(34.9) == nil)
    #expect(shown(35) == 35)
    #expect(shown(36.9) == 35)
    #expect(shown(37) == nil)
}

@Test func replayTakesAFreshSpeakerLabelButWithholdsErasedRows() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let database = fixture.context.database
    let tape = try fixture.recording(0, seconds: 20)
    let kept = try fixture.speech(2, segment: tape, text: "Kept")
    let renamed = try fixture.speech(6, segment: tape, text: "Renamed")
    let erased = try fixture.speech(12, segment: tape, text: "Erased")
    let window = replayWindow(fixture, 0, 20)
    let items = try await RecentReplayWindow.items(in: window, context: fixture.context)
    #expect(items.map(\.source) == [kept, renamed, erased].map(\.source))
    let before = try await TimelineEvidence.load(
        items: items,
        context: fixture.context,
        window: window
    )
    guard case .audio(var record) = renamed.source else {
        Issue.record("Expected a transcript")
        return
    }
    record.speaker = "Speaker 2"
    #expect(try database.transcripts.updateSpeakers(of: [record]) == 1)
    try database.transcripts.delete(
        from: fixture.start.addingTimeInterval(12),
        to: fixture.start.addingTimeInterval(14)
    )

    let evidence = try await TimelineEvidence.load(
        items: items,
        context: fixture.context,
        window: window
    )

    let keptSource = try timelineSource(kept)
    let renamedSource = try timelineSource(renamed)
    #expect(evidence.lines.map(\.text) == ["Kept", "Renamed"])
    #expect(evidence.lines.map(\.title) == ["Speaker 1 · Microphone", "Speaker 2 · Microphone"])
    #expect(evidence.unavailable.map(\.reason) == [.deleted])
    #expect(evidence.selection.length == 20)
    #expect(evidence.selection.periods.first?.item == items.first)
    #expect(evidence.speech[keptSource] == before.speech[keptSource])
    let steady = try #require(before.speech[keptSource])
    #expect(try steady.isCurrent(in: database))
    let stale = try #require(before.speech[renamedSource])
    #expect(try !stale.isCurrent(in: database))
    let fresh = try #require(evidence.speech[renamedSource])
    #expect(fresh.record.speaker == "Speaker 2")
    #expect(fresh.range == stale.range)
    #expect(try fresh.isCurrent(in: database))

    let focused = try await TimelineEvidence.load(items: items, context: fixture.context)
    #expect(focused.lines.map(\.text) == ["Kept"])
    #expect(focused.unavailable.map(\.reason) == [.changed, .deleted])
}

@Test func replayNeverLetsAReplacedRowRideOnAReusedID() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let database = fixture.context.database
    let tape = try fixture.recording(0, seconds: 20)
    let kept = try fixture.speech(2, segment: tape, text: "Kept")
    let last = try fixture.speech(8, segment: tape, text: "Original")
    let window = replayWindow(fixture, 0, 20)
    let items = try await RecentReplayWindow.items(in: window, context: fixture.context)
    #expect(items.map(\.source) == [kept, last].map(\.source))
    guard case .audio(let original) = last.source else {
        Issue.record("Expected a transcript")
        return
    }
    try database.transcripts.delete(
        from: fixture.start.addingTimeInterval(8),
        to: fixture.start.addingTimeInterval(10)
    )
    let replaced = try database.transcripts.insert(
        TranscriptRecord(
            audioSegmentID: tape.id,
            stream: .mic,
            startedAt: fixture.start.addingTimeInterval(8),
            endedAt: fixture.start.addingTimeInterval(10),
            speaker: "Speaker 1",
            text: "Replacement"
        )
    )
    #expect(replaced.id == original.id)
    #expect(try TimelineEvidence.stored(last.source, database: database) != last.source)

    let evidence = try await TimelineEvidence.load(
        items: items,
        context: fixture.context,
        window: window
    )

    #expect(evidence.lines.map(\.text) == ["Kept"])
    #expect(evidence.unavailable.map(\.reason) == [.changed])
    #expect(evidence.speech.count == 1)
    #expect(
        !TimelineEvidence.continues(
            .audio(replaced),
            from: .audio(original)
        )
    )
    var moved = original
    moved.startedAt = fixture.start.addingTimeInterval(40)
    moved.endedAt = fixture.start.addingTimeInterval(42)
    #expect(!TimelineEvidence.continues(.audio(moved), from: .audio(original)))
    var unlinked = original
    unlinked.audioSegmentID = nil
    #expect(!TimelineEvidence.continues(.audio(unlinked), from: .audio(original)))
    var relabeled = original
    relabeled.speaker = "Speaker 3"
    #expect(TimelineEvidence.continues(.audio(relabeled), from: .audio(original)))
}

@Test func replaySoundPlaysOnlyTheWindowFromBothOverlappingSources() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let context = fixture.context
    let micTape = try fixture.recording(-2, seconds: 14)
    let roomTape = try fixture.recording(-1, seconds: 12, stream: .system)
    let mic = try fixture.speech(-2, length: 14, segment: micTape, text: "Mic")
    let room = try fixture.speech(-1, length: 12, stream: .system, segment: roomTape, text: "Room")
    let window = replayWindow(fixture, 0, 10)
    let items = try await RecentReplayWindow.items(in: window, context: context)
    #expect(items.map(\.source) == [mic, room].map(\.source))
    let evidence = try await TimelineEvidence.load(items: items, context: context, window: window)
    let micSource = try timelineSource(mic)
    let roomSource = try timelineSource(room)
    #expect(evidence.speech[micSource]?.range == 2...12)
    #expect(evidence.speech[roomSource]?.range == 1...11)
    let sources = [micSource: mic, roomSource: room]

    let clips = try await TimelineClip.load(
        evidence.speech,
        items: sources,
        context: context,
        offloaded: nil
    )

    let second = TimelineFixture.rate
    func tones(_ values: ClosedRange<Int>) -> [Int16] {
        values.flatMap { [Int16](repeating: Int16($0 * 1_000), count: second) }
    }
    let heard = try clips.map { TimelineFixture.samples(in: try #require($0.data)) }
    #expect(clips.map(\.source) == [micSource, roomSource])
    #expect(heard == [tones(3...12), tones(2...11)])

    let micSpeech = try #require(evidence.speech[micSource])
    #expect(try micSpeech.isCurrent(in: context.database))
    let wider = TimelineSpeech(
        record: micSpeech.record,
        segment: micSpeech.segment,
        range: 0...12,
        window: window
    )
    let unclipped = TimelineSpeech(
        record: micSpeech.record,
        segment: micSpeech.segment,
        range: 2...12
    )
    #expect(try !unclipped.isCurrent(in: context.database))
    #expect(try !wider.isCurrent(in: context.database))
    let widened = try await TimelineClip.load(
        [micSource: wider],
        items: [micSource: mic],
        context: context,
        offloaded: nil
    )
    #expect(widened.map(\.data) == [nil])

    guard case .audio(var record) = room.source else {
        Issue.record("Expected a transcript")
        return
    }
    record.speaker = "Speaker 2"
    #expect(try context.database.transcripts.updateSpeakers(of: [record]) == 1)
    let roomSpeech = try #require(evidence.speech[roomSource])
    #expect(try !roomSpeech.isCurrent(in: context.database))
    await #expect(throws: TimelineChanged.self) {
        try await TimelineClip.load(
            evidence.speech,
            items: sources,
            context: context,
            offloaded: nil
        )
    }
    try context.database.transcripts.delete(
        from: fixture.start.addingTimeInterval(-2),
        to: fixture.start.addingTimeInterval(12)
    )
    #expect(try !micSpeech.isCurrent(in: context.database))
}

@Test func replayFramesFollowEachMomentsDisplayAndNeverLeadOrLinger() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let context = fixture.context
    _ = try fixture.moment(-10, updated: 3, app: "Unselected")
    let opened = try fixture.moment(1, updated: 3, app: "Opened")
    let left = try fixture.moment(5, updated: 15, app: "Left")
    let right = try fixture.moment(20, updated: 30, app: "Right")
    let slow = try fixture.moment(35, updated: 45, app: "Slow")
    let instant = try fixture.moment(50, app: "Instant")
    try fixture.frameRows([-5, -1, 6, 8, 10, 12, 14, 43, 50.5])
    try fixture.frameRows([22, 25], display: 2)
    let window = replayWindow(fixture, 0, 60)

    let evidence = try await TimelineEvidence.load(
        items: [instant, slow, right, left, opened],
        context: context,
        window: window
    )

    #expect(
        evidence.frames.map { $0.map { $0.record.capturedAt.timeIntervalSince(fixture.start) } }
            == [[6, 8, 10, 12, 14, 22, 25, 43, 50.5]]
    )
    func shown(_ offset: TimeInterval) -> TimeInterval? {
        evidence.selection.place(at: offset).flatMap { evidence.frame(at: $0) }.map {
            $0.record.capturedAt.timeIntervalSince(fixture.start)
        }
    }
    #expect(shown(0) == nil)
    #expect(shown(1.5) == nil)
    #expect(shown(7) == 6)
    #expect(shown(16) == nil)
    #expect(shown(23) == 22)
    let rightPlace = try #require(evidence.selection.place(at: 23))
    #expect(evidence.frame(at: rightPlace)?.record.displayID == 2)
    #expect(shown(36) == nil)
    #expect(shown(41.5) == 43)
    #expect(shown(44) == 43)
    let selected = try #require(evidence.selection.offset(of: try timelineSource(instant)))
    #expect(selected == 50)
    #expect(shown(selected) == 50.5)
    #expect(shown(51.9) == 50.5)
    #expect(shown(52.5) == nil)

    let focused = try await TimelineEvidence.load(items: [right], context: context)
    #expect(
        focused.frames.map { $0.map { $0.record.capturedAt.timeIntervalSince(fixture.start) } }
            == [[22, 25]]
    )
}

@Test func replayKeepsTheCarriedFrameOnTheMomentsDisplayAndTheLastImageAtTheEnd() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let context = fixture.context
    let spanning = try fixture.moment(-20, updated: 70, app: "Spanning")
    try fixture.frameRows([-10, 4, 6, 8])
    try fixture.frameRows([-12, -2], display: 2)
    let window = replayWindow(fixture, 0, 60)

    let evidence = try await TimelineEvidence.load(
        items: [spanning],
        context: context,
        window: window
    )

    #expect(
        evidence.frames.map { $0.map { $0.record.capturedAt.timeIntervalSince(fixture.start) } }
            == [[-10, 4, 6, 8]]
    )
    func shown(_ offset: TimeInterval) -> TimeInterval? {
        evidence.selection.place(at: offset).flatMap { evidence.frame(at: $0) }.map {
            $0.record.capturedAt.timeIntervalSince(fixture.start)
        }
    }
    #expect(shown(0) == -10)
    #expect(shown(5) == 4)
    #expect(shown(59.5) == 8)
    #expect(shown(60) == 8)
    #expect(evidence.selection.length == 60)
}

@Test func replayLoadTakesTheCurrentVersionOfGrownRecordsAndNothingDeleted() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let context = fixture.context
    let database = context.database
    let tape = try fixture.recording(0, seconds: 30)
    let growing = try fixture.moment(10, updated: 12, app: "Growing", text: "First line")
    let spoken = try fixture.speech(14, segment: tape, text: "Words")
    _ = try fixture.moment(30, updated: 32, app: "Gone")
    try fixture.frameRows([11, 16, 19])
    let window = replayWindow(fixture, 0, 40)
    let items = try await RecentReplayWindow.items(in: window, context: context)
    let before = try await TimelineEvidence.load(items: items, context: context, window: window)
    guard case .screen(var moment) = growing.source, case .audio(var record) = spoken.source else {
        Issue.record("Expected one screen moment and one transcript")
        return
    }
    moment.text += "\nSecond line"
    moment.updatedAt = fixture.start.addingTimeInterval(20)
    try database.moments.update(moment)
    record.speaker = "Speaker 2"
    #expect(try database.transcripts.updateSpeakers(of: [record]) == 1)
    try database.moments.delete(
        from: fixture.start.addingTimeInterval(29),
        to: fixture.start.addingTimeInterval(33)
    )

    let evidence = try await TimelineEvidence.load(items: items, context: context, window: window)

    #expect(evidence.lines.map(\.text) == ["First line\nSecond line", "Words"])
    #expect(evidence.unavailable.map(\.reason) == [.deleted])
    let current = try #require(try TimelineEvidence.stored(growing.source, database: database))
    #expect(evidence.selection.periods.first?.item.source == current)
    #expect(
        evidence.selection.periods.map {
            [$0.start, $0.end].map { $0.timeIntervalSince(fixture.start) }
        } == [[10, 20], [14, 16]]
    )
    #expect(
        evidence.frames.map { $0.map { $0.record.capturedAt.timeIntervalSince(fixture.start) } }
            == [[11, 16, 19]]
    )
    let late = try #require(evidence.selection.place(at: 18))
    #expect(evidence.frame(at: late)?.record.capturedAt == fixture.start.addingTimeInterval(16))
    let speech = try #require(evidence.speech[try timelineSource(spoken)])
    #expect(speech.record.speaker == "Speaker 2")
    #expect(try speech.isCurrent(in: database))

    await #expect(throws: TimelineChanged.self) {
        try await TimelineEvidence.probe(before.selection.stretches[0], context: context)
    }
    let focused = try await TimelineEvidence.load(items: items, context: context)
    #expect(focused.lines.isEmpty)
    #expect(focused.unavailable.map(\.reason) == [.changed, .changed, .deleted])
}

@Test func replayFetchPagesThroughLongRecordsThatBeganBeforeTheWindow() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let tape = try fixture.recording(-1, seconds: 2)
    let count = RecentReplayWindow.pageSize + 3
    for index in 0..<count {
        let began = -TimeInterval(index / 3) * 3_600 - 1
        _ = try fixture.moment(began, updated: 5, app: "Long\(index % 4)")
        _ = try fixture.speech(began, length: 5 - began, segment: tape, text: "Long \(index)")
        _ = try fixture.moment(began - 10, updated: began - 5, app: "Ended")
    }

    let items = try await RecentReplayWindow.items(
        in: replayWindow(fixture, 0, 60),
        context: fixture.context
    )

    let screens = items.filter { if case .screen = $0.source { true } else { false } }
    #expect(screens.count == count)
    #expect(items.count == count * 2)
    #expect(Set(items.map { try? timelineSource($0) }).count == count * 2)
    #expect(items.map(\.time) == items.map(\.time).sorted())
}
